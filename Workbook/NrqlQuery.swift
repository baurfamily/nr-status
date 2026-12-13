//
//  NrqlQuery.swift
//  NR Status
//
//  Created by Eric Baur on 10/14/24.
//

import Foundation
#if !WORKBOOK_WIDGET
import CodeEditorView
import LanguageSupport
#endif
import CryptoKit

@Observable class NrqlQuery : Identifiable, Equatable {
    enum State {
        case idle
        case running
        case loaded(NrdbResultContainer)
        case sqlLoaded(SQLResult)
        case jsonLoaded(JSONValue)
        case consoleLoaded
        case failed(String)
    }
    
    // this is the full text, including comments
    var text: String = "" {
        willSet { textWillUpdate(to: newValue) }
    }
    
    // this is just the functional part, minus comments
    private(set) var nrql: String
    
    // the Lua code if this is a script cell; nil otherwise
    private(set) var script: String?
    
    // set by the cell that owns this, since the fence isn't visible to say which it is; a lone
    // query's kind comes from the text, and text without a fence is NRQL
    var kind: NrqlCellKind
    
    var isScript: Bool { kind == .lua }
    var isSQL: Bool { kind == .sql }

    // Chart settings from the cell's configuration fence, if it has one.
    private(set) var format: ChartFormat?
    
    static func == (lhs: NrqlQuery, rhs: NrqlQuery) -> Bool {
        lhs.text == rhs.text
    }
    
#if !WORKBOOK_WIDGET
    var position: CodeEditor.Position
    var messages: Set<TextLocated<Message>> = Set()
#endif
    
    // Views switch on this, so a new result replaces the "running" content and
    // charts that copy their data at creation get rebuilt with the new results.
    // Always change it through setState(_:) so updates happen on the main actor.
    private(set) var state: State = .idle
    
    // when the current result arrived; cells reading this one compare against it
    private(set) var loadedAt: Date?
    private(set) var resultIsCached = false
    private(set) var resultCacheIsStale = false
    private(set) var cacheError: String?
    private(set) var resultExportPath: String?
    private(set) var resultExportedAt: Date?
    private(set) var resultExportError: String?
    private(set) var runStartedAt: Date?
    private(set) var runStage = ""

    private(set) var loadedConnection: NrqlConnection.Snapshot?
    private(set) var loadedDocumentConfig: NrqlConnection?
    private(set) var loadedBindings: [LuaRuntime.PriorResult]?
    private(set) var bindingResults: [BindingResult] = []
    private(set) var failedBindingResponse: JSONValue?
    private(set) var printedOutput: [String]?
    private(set) var lastExecutionError: String?
    private(set) var lastExecutionErrorAt: Date?
    
    // the query as last sent, with `{{ }}` expressions replaced; nil before a run
    private(set) var executedNrql: String?
    private(set) var executedVariables: String?
    private(set) var executedBindings: [LuaRuntime.Variable]?
    
    // how later cells refer to this result: `results.<name>`
    var name: String? { format?.name }
    var resultNames: [String] {
        kind == .nerdgraph ? NerdgraphCellSource(stored: text).bindingNames : name.map { [$0] } ?? []
    }

    var namedResults: [LuaRuntime.PriorResult] {
        guard hasResult else { return [] }
        if let value = jsonResult {
            if let loadedBindings { return loadedBindings }
            let bindings = (try? NerdgraphCellSource(stored: text).resultBindings()) ?? []
            return bindings.compactMap { binding in
                if let literal = binding.value { return .init(name: binding.name, value: .string(literal)) }
                guard binding.isWholeResponse else { return nil }
                return .init(name: binding.name, value: value.luaValue)
            }
        }
        guard let name, let container = resultContainer else { return [] }
        return [.init(name: name, value: LuaResultBridge.luaValue(from: container))]
    }
    
    @ObservationIgnored private var runningTask: Task<Void, Never>?
    @ObservationIgnored private var executionID = UUID()
    
    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }
    
    // the data from the last successful run; nil while a new run is in flight
    var resultContainer: NrdbResultContainer? {
        if case .loaded(let container) = state { return container }
        if case .sqlLoaded(let result) = state { return result.resultContainer() }
        return nil
    }

    var resultRowCount: Int? {
        switch state {
        case .loaded(let container): return container.data.count
        case .sqlLoaded(let result): return result.rowCount
        default: return nil
        }

    }

    var hasChartResult: Bool {
        if case .loaded = state { return true }
        if case .sqlLoaded = state { return true }
        return false
    }

    var jsonResult: JSONValue? {
        if case .jsonLoaded(let value) = state { return value }
        return failedBindingResponse
    }

    var hasResult: Bool {
        if case .jsonLoaded = state { return true }
        if case .consoleLoaded = state { return true }
        if case .sqlLoaded = state { return true }
        return resultContainer != nil
    }

    var inspectedBindings: [BindingResult] {
        if !bindingResults.isEmpty { return bindingResults }
        return namedResults.compactMap { result in
            guard let name = result.name else { return nil }
            return BindingResult(name: name, value: try? JSONValue(luaValue: result.value))
        }
    }

    var showsResultPane: Bool {
        kind != .nerdgraph || format?.hidesChart != true || isRunning || errorMessage != nil
            || jsonResult?.graphQLErrors.isEmpty == false
    }

    var displayedJSON: Result<JSONValue, Error>? {
        guard format?.showsBindings != true else { return nil }
        guard format?.hidesChart != true || failedBindingResponse != nil else { return nil }
        if let jsonResult { return .success(jsonResult) }
        guard format?.showsJSON == true, let container = resultContainer else { return nil }
        return Result { try JSONValue(luaValue: LuaResultBridge.rowsValue(from: container)) }
    }

    var displayedConsole: [String]? {
        isScript && format?.showsConsole == true ? printedOutput : nil
    }

    var variables: String {
        kind == .nerdgraph ? NerdgraphCellSource(stored: text).variables : ""
    }

    var expressionCode: String {
        if let script { return script }
        let source = kind == .nerdgraph ? variables : kind == .markdown ? kind.unwrap(text) : nrql
        let expressions = NrqlInterpolation.expressions(in: source)
        let bindings = kind == .nerdgraph ? NerdgraphCellSource(stored: text).bindingExpressions : []
        return (expressions + bindings).joined(separator: "\n")
    }

    var readsDocumentConfig: Bool { LuaRuntime.referencesConfiguration(in: expressionCode) }
    
    var errorMessage: String? {
        if case .failed(let message) = state { return message }
        return lastExecutionError
    }
    
    var id: String { hash(nrql: self.nrql) }
    
    var title: String {
        if kind == .config { return "Document Config" }
        if kind == .markdown {
            let heading = kind.unwrap(text).split(separator: "\n").first { $0.hasPrefix("#") }
            return heading.map { $0.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) } ?? "Markdown"
        }
        let defaultTitle = kind == .nerdgraph ? "Nerdgraph Query"
            : isScript ? "Lua Script"
            : isSQL ? "SQL Query"
            : "NRQL Query"
        if let title = format?.title { return title }
        guard format == nil else { return defaultTitle }
        let code = kind == .nerdgraph ? NerdgraphCellSource(stored: text).query : kind.unwrap(text)
        guard let first = code.components(separatedBy: "\n").first else { return defaultTitle }
        let titleString = first.trimmingCharacters(in: .whitespaces)
        let prefix = kind == .nerdgraph ? "#" : isScript || isSQL ? "--" : "//"
        guard titleString.hasPrefix(prefix), !titleString.hasPrefix("--[[") else { return defaultTitle }
        let title = titleString.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return defaultTitle }
        
        return title
    }
    
    init(from text: String, kind: NrqlCellKind? = nil, run: Bool = false) {
        let detected = NrqlCellKind.detect(in: text)
        self.kind = kind ?? (detected == .markdown ? .nrql : detected)
        self.nrql = ""
        self.text = text
#if !WORKBOOK_WIDGET
        self.position = .init(selections: [NSMakeRange(0, 0)], verticalScrollPosition: 0)
        self.messages = Set<TextLocated<Message>>()
#endif
        
        textWillUpdate(to: text)
        
        if run {
            self.run()
        }
    }
    
    /// Runs the query and waits for the result; see `state` for the outcome.
    /// `results` are the earlier cell results that `{{ }}` expressions can read.
    /// `defaults` supplies document settings for routing and the Lua `config` global.
    @MainActor func getData(
        results: [LuaRuntime.PriorResult] = [], defaults: NrqlConnection = NrqlConnection(),
        profiles: NerdgraphProfiles = .shared, session: URLSession = .shared,
        workingDirectory: URL? = nil
    ) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        executionID = id
        let script = script
        let nrql = nrql
        let source = NrqlCellSource(stored: text)
        let graphQL = kind == .nerdgraph ? NerdgraphCellSource(stored: text) : nil
        let console = format?.showsConsole == true
        let options = Result {
            try NrqlConnection.parse(source.configuration ?? "")
        }
        setState(.running)
        setRunStage(initialRunStage)
        setExecuted(nil)
        lastExecutionError = nil
        lastExecutionErrorAt = nil
        loadedBindings = nil
        executedBindings = nil
        
        do {
            let options = try options.get()
#if !WORKBOOK_WIDGET
            if kind == .sql {
                guard NrqlCellSource.value("connection", in: source.configuration ?? "").isEmpty else {
                    throw NrqlConnection.ConfigurationError(
                        message: "External SQL connections are not yet supported."
                    )
                }
                let timeout = try source.nrqlTimeout() ?? SQLRuntime.defaultTimeout
                setRunStage("Running DuckDB SQL")
                let value = try await SQLRuntime.runAsync(
                    nrql, results: results, config: defaults,
                    mapping: .init(configuration: source.configuration ?? ""),
                    workingDirectory: workingDirectory,
                    timeout: timeout,
                    onPhase: { [weak self] phase in
                        Task { @MainActor in
                            guard let self, self.executionID == id else { return }
                            self.setRunStage(phase.label)
                        }
                    }
                )
                guard !Task.isCancelled, executionID == id else { return }
                setRunStage("Preparing SQL results")
                setState(.sqlLoaded(SQLResult(value: value)))
                return
            }
#else
            if kind == .sql {
                throw NrqlConnection.ConfigurationError(message: "SQL cells are not available in widgets.")
            }
#endif
            guard !console || script != nil else {
                throw NrqlConnection.ConfigurationError(message: "Console display is only available for Lua cells.")
            }
            let consumesConfig = readsDocumentConfig
            let documentConfig = script != nil || consumesConfig
                ? try defaults.effectiveConfiguration(profiles: profiles.load()) : NrqlConnection()
            let configSnapshot = consumesConfig ? documentConfig : nil
            if let script {
                setRunStage("Running Lua script")
                let outcome = await Self.runScript(script, results: results, config: documentConfig, console: console)
                guard !Task.isCancelled, executionID == id else { return }
                setState(outcome.state, documentConfig: configSnapshot, printedOutput: outcome.output)
                return
            }
            if let graphQL {
                guard graphQL.isClosed else {
                    throw NrqlConnection.ConfigurationError(message: "Close the GraphQL and variables fences with ```.")
                }
                setRunStage("Preparing GraphQL variables")
                let variables = try await Task.detached {
                    try NrqlInterpolation.expandJSON(graphQL.variables, results: results, config: documentConfig)
                }.value
                guard !Task.isCancelled, executionID == id else { return }
                let connection = options.inheriting(defaults)
                let snapshot = try connection.snapshot(profiles: profiles.load(), requiresAccounts: false)
                let config = try connection.resolve(profiles: profiles, requiresAccounts: false)
                setExecuted(graphQL.operation, variables: try variables.encodedText(pretty: true))
                setRunStage("Waiting for NerdGraph")
                let value: JSONValue = try await NerdgraphClient(config: config, session: session).sendResponse(
                    graphQL.operation, variables: variables
                )
                guard !Task.isCancelled, executionID == id else { return }
                setRunStage("Extracting bindings")
                guard case .object = value else {
                    throw NrqlConnection.ConfigurationError(message: "Nerdgraph returned an invalid response: expected a JSON object.")
                }
                let bindings: [LuaRuntime.Variable]
                do {
                    bindings = try graphQL.resultBindings()
                    executedBindings = bindings
                } catch {
                    setState(.failed(error.localizedDescription), response: value)
                    return
                }
                let inspected = await Task.detached {
                    bindings.map { binding -> BindingResult in
                        if let literal = binding.value {
                            return BindingResult(name: binding.name, value: .string(literal), literalValue: literal)
                        }
                        guard let expression = binding.expression else {
                            return BindingResult(name: binding.name, value: value)
                        }
                        do {
                            let extracted = try LuaRuntime.run(
                                "return (\(expression))", results: results, config: documentConfig, response: value
                            ).value
                            if case .nil = extracted {
                                throw NrqlConnection.ConfigurationError(message: "The expression has no value.")
                            }
                            return BindingResult(
                                name: binding.name, expression: expression, value: try JSONValue(luaValue: extracted)
                            )
                        } catch {
                            return BindingResult(
                                name: binding.name, expression: expression,
                                error: "Nerdgraph variable '\(binding.name)': \(error.localizedDescription)"
                            )
                        }
                    }
                }.value
                guard !Task.isCancelled, executionID == id else { return }
                let errors = inspected.compactMap(\.error)
                if !errors.isEmpty {
                    setState(.failed(errors.joined(separator: "\n")), bindingResults: inspected, response: value)
                } else {
                    let exported = inspected.compactMap { binding -> LuaRuntime.PriorResult? in
                        guard let value = binding.value else { return nil }
                        return .init(name: binding.name, value: value.luaValue)
                    }
                    setState(.jsonLoaded(value), connection: snapshot, documentConfig: configSnapshot,
                             bindings: exported, bindingResults: inspected)
                }
                return
            }
            let timeout = try source.nrqlTimeout() ?? Queries.defaultNrqlTimeout
            let sent = try await Task.detached {
                try NrqlInterpolation.expand(nrql, results: results, config: documentConfig)
            }.value
            guard !Task.isCancelled, executionID == id else { return }
            let connection = options.inheriting(defaults)
            let snapshot = try connection.snapshot(profiles: profiles.load())
            let config = try connection.resolve(profiles: profiles)
            setExecuted(sent)
            setRunStage("Waiting for New Relic")
            let container = try await Queries(config: config, session: session).getNrqlData(query: sent, timeout: timeout)
            // a newer run has taken over, so don't clobber its state
            guard !Task.isCancelled, executionID == id else { return }
            
            setState(container.map { .loaded($0) } ?? .failed("The query returned no data"),
                     connection: snapshot, documentConfig: configSnapshot)
        } catch {
            guard !Task.isCancelled, executionID == id else { return }
            
            setState(.failed(error.localizedDescription))
        }
    }
    
    /// Runs Lua off the main actor; the script's `emit` or `return` value becomes this cell's result.
    private static func runScript(
        _ script: String, results: [LuaRuntime.PriorResult], config: NrqlConnection, console: Bool
    ) async -> (state: State, output: [String]) {
        await Task.detached {
            var output: [String] = []
            do {
                let outcome = try LuaRuntime.run(script, results: results, config: config, onOutput: { output = $0 })
                if console, case .nil = outcome.value {
                    return (State.consoleLoaded, output)
                }
                return (State.loaded(try LuaResultBridge.container(from: outcome.value)), output)
            } catch {
                return (State.failed(error.localizedDescription), output)
            }
        }.value
    }
    
    /// Starts a run without waiting, cancelling any run still in flight.
    func run(results: [LuaRuntime.PriorResult] = []) {
        runningTask?.cancel()
        runningTask = Task { await getData(results: results) }
    }

    @MainActor func clearResults() {
        runningTask?.cancel()
        runningTask = nil
        executionID = UUID()
        setState(.idle)
        loadedAt = nil
        resultIsCached = false
        resultCacheIsStale = false
        cacheError = nil
        runStartedAt = nil
        runStage = ""
        loadedConnection = nil
        loadedDocumentConfig = nil
        loadedBindings = nil
        executedBindings = nil
        setExecuted(nil)
        lastExecutionError = nil
        lastExecutionErrorAt = nil
    }
    
    @MainActor func setState(
        _ newState: State, connection: NrqlConnection.Snapshot? = nil, documentConfig: NrqlConnection? = nil,
        bindings: [LuaRuntime.PriorResult]? = nil, bindingResults: [BindingResult] = [], response: JSONValue? = nil,
        printedOutput: [String]? = nil, cachedAt: Date? = nil, cacheIsStale: Bool = false,
        executionError: String? = nil, executionErrorAt: Date? = nil
    ) {
        self.bindingResults = bindingResults
        failedBindingResponse = response
        self.printedOutput = printedOutput
        switch newState {
        case .loaded, .sqlLoaded, .jsonLoaded, .consoleLoaded:
            loadedAt = cachedAt ?? Date()
            resultIsCached = cachedAt != nil
            resultCacheIsStale = cacheIsStale
            loadedConnection = connection
            loadedDocumentConfig = documentConfig
            loadedBindings = bindings
            lastExecutionError = executionError
            lastExecutionErrorAt = executionErrorAt
        default:
            loadedBindings = nil
            if case .running = newState {
                runStartedAt = Date()
                resultIsCached = false
                resultCacheIsStale = false
                cacheError = nil
                resultExportError = nil
                lastExecutionError = nil
                lastExecutionErrorAt = nil
            }
            if case .failed(let message) = newState {
                lastExecutionError = message
                lastExecutionErrorAt = executionErrorAt ?? Date()
            }
        }
        state = newState
    }

    @MainActor func setCacheError(_ message: String?) {
        cacheError = message
    }

    @MainActor func setResultExportStatus(path: String?, writtenAt: Date?, error: String?) {
        resultExportPath = path ?? resultExportPath
        if let writtenAt { resultExportedAt = writtenAt }
        resultExportError = error
    }

    @MainActor private func setRunStage(_ stage: String) {
        runStage = stage
    }

    private var initialRunStage: String {
        switch kind {
        case .sql: "Preparing SQL"
        case .lua: "Preparing Lua script"
        case .nerdgraph: "Preparing GraphQL"
        case .nrql: "Preparing query"
        case .markdown, .config: "Preparing"
        }
    }
    
    @MainActor private func setExecuted(_ nrql: String?, variables: String? = nil) {
        executedNrql = nrql
        executedVariables = variables
    }
    
    private func hash(nrql: String) -> String {
        SHA256.hash( data:Data(nrql.utf8) ).description
    }
    
    private func textWillUpdate(to newValue: String) {
        if kind == .nerdgraph {
            let source = NerdgraphCellSource(stored: newValue)
            format = source.format
            script = nil
            nrql = source.operation
            return
        }
        guard kind == .nrql || kind == .lua || kind == .sql else {
            format = nil
            script = nil
            nrql = ""
            return
        }
        let code = kind.unwrap(newValue)
        format = NrqlCellSource(stored: newValue).configuration.map(ChartFormat.parseMetadata)
        let body = code
        if kind == .lua {
            script = body
            nrql = ""
            return
        }
        if kind == .sql {
            script = nil
            nrql = body
            return
        }
        script = nil
        let lines = body.split(separator: "\n").filter { !$0.starts(with: "//") }
        let nrql = lines.joined(separator: "\n")
        if nrql != self.nrql {
            self.nrql = nrql
        }
    }
}
