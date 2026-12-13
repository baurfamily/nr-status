//
//  NRQL_EditorDocument.swift
//  NRQL Editor
//
//  Created by Eric Baur on 10/14/24.
//

import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static var nrMarkdown: UTType {
        UTType(exportedAs: "net.baurhome.nrmd", conformingTo: .plainText)
    }
}

/// One blank-line separated block of the document, shown as its own editor with
/// the query's results beneath it. The file text is the source of truth; cells
/// are derived from it on load and joined back together on save.
struct NrqlCell: Identifiable {
    let id = UUID()
    var isCollapsed = false
    // set on a new cell so its editor takes the keyboard once it appears
    var focusOnAppear = false

    // set at creation and by `convert`; sticky, so typing a fence doesn't change what the editor shows
    private(set) var kind: NrqlCellKind

    var text: String {
        didSet { query.text = text }
    }

    /// What the editor shows: the text, minus a code cell's fence lines.
    var editorText: String {
        get { kind.unwrap(text) }
        set { text = storedText(forEditorText: newValue) }
    }

    var configurationText: String {
        get { kind == .config ? editorText : NrqlCellSource(stored: text).configuration ?? "" }
        set {
            if kind == .config {
                editorText = newValue
            } else {
                var source = NrqlCellSource(stored: text)
                source.configuration = newValue
                text = source.storedText
            }
        }
    }

    var widgetID: UUID? {
        UUID(uuidString: NrqlCellSource.value("widget-id", in: configurationText))
    }

    var canPublishWidget: Bool {
        kind == .markdown || kind == .nrql || kind == .lua
    }

    func storedText(forEditorText value: String) -> String {
        NrqlCellSource(
            configuration: NrqlCellSource(stored: text).configuration,
            code: kind.wrap(value)
        ).storedText
    }

    mutating func removeConfiguration() {
        text = NrqlCellSource(stored: text).code
    }

    mutating func setChartHeight(_ lines: Int?) {
        configurationText = NrqlCellSource.updating(
            "height", values: lines.map { [String(max(1, $0))] } ?? [], in: configurationText
        )
    }

    mutating func setCollapsed(_ collapsed: Bool) {
        isCollapsed = collapsed
        guard kind != .markdown, kind != .config else { return }
        configurationText = NrqlCellSource.updating(
            "collapsed", values: [collapsed ? "true" : "false"], in: configurationText
        )
    }

    mutating func setTitle(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        configurationText = NrqlCellSource.updating(
            "title", values: trimmed.isEmpty ? [] : [trimmed], in: configurationText
        )
    }

    mutating func addResultBinding(name: String, expression: String?) throws {
        guard kind == .nerdgraph else {
            throw NrqlConnection.ConfigurationError(message: "Result extraction is only available for Nerdgraph cells.")
        }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LuaRuntime.Variable.isIdentifier(name) else {
            throw NrqlConnection.ConfigurationError(message: "Use a Lua identifier for the binding name: letters, digits, or underscores, starting with a letter or underscore, and not a keyword.")
        }
        let source = NerdgraphCellSource(stored: text)
        let bindings = try source.resultBindings()
        guard !bindings.contains(where: { $0.name == name }) else {
            throw NrqlConnection.ConfigurationError(message: "A binding named '\(name)' already exists.")
        }
        guard let expression else {
            guard !bindings.contains(where: \.isWholeResponse) else {
                throw NrqlConnection.ConfigurationError(
                    message: "This cell already has a whole-response variable. Change its name in Settings."
                )
            }
            configurationText = NrqlCellSource.updating("var", values: [name], in: configurationText)
            return
        }
        guard !expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NrqlConnection.ConfigurationError(message: "A result extraction requires a Lua expression.")
        }
        configurationText = try NerdgraphCellSource.updatingExtractions(
            source.extractionBindings + [.init(name: name, expression: expression)], in: configurationText
        )
    }

    // a reference type, so running it doesn't mutate the document
    let query: NrqlQuery

    init(text: String, kind: NrqlCellKind? = nil, focusOnAppear: Bool = false) {
        let kind = kind ?? NrqlCellKind.detect(in: text)
        self.kind = kind
        self.focusOnAppear = focusOnAppear
        self.query = NrqlQuery(from: text, kind: kind)
        self.text = text
        self.isCollapsed = !focusOnAppear && (
            self.query.format?.hasCollapsedOverride == true
                ? self.query.format?.isCollapsed == true
                : kind == .config || self.query.format?.hidesQuery == true
        )
    }

    /// Changes the kind of cell, keeping what's in the editor.
    mutating func convert(to newKind: NrqlCellKind) {
        guard newKind != kind else { return }
        let shown = editorText
        kind = newKind
        query.kind = newKind
        editorText = shown
        if newKind == .markdown { removeConfiguration() }
    }

    // comment-only cells have nothing to run
    var isRunnable: Bool {
        guard kind == .nrql || kind == .lua || kind == .sql || kind == .nerdgraph else { return false }
        let code = query.script ?? query.nrql
        return !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct NRQL_EditorDocument: FileDocument {
    var cells: [NrqlCell]
    var focusedCellId: NrqlCell.ID?

    // Document copies share the runs just as they share the cells' query objects.
    private final class Execution {
        @MainActor var tasks: [UUID: Task<Void, Never>] = [:]
        @MainActor var workingDirectory: URL?
        @MainActor var sourceURL: URL?
    }
    private let execution = Execution()

    var text: String {
        NrqlDocumentParser.join(cells.map(\.text))
    }

    init(text: String = "```nrql\n// Title of query\nFROM \n```") {
        cells = Self.cells(from: text)
    }

    static var readableContentTypes: [UTType] { [.nrMarkdown] }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
            let string = String(data: data, encoding: .utf8)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        cells = Self.cells(from: string)
    }

    private static func cells(from text: String) -> [NrqlCell] {
        NrqlDocumentParser.blocks(text).enumerated().map { index, block in
            let isProseRule = index > 0 && block.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("---")
            return NrqlCell(text: block, kind: isProseRule ? .markdown : nil)
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        .init(regularFileWithContents: Data(text.utf8))
    }

    @MainActor func useSourceURL(_ url: URL?, restoreAsynchronously: Bool = true) {
        execution.workingDirectory = url?.deletingLastPathComponent()
        execution.sourceURL = url
        guard let url, restoreAsynchronously else { return }
        Task {
            await restoreCachedResults(from: url)
        }
    }

    @MainActor func restoreCachedResults(from url: URL) async {
        let identities = cacheIdentities()
        let entries = await Task.detached {
            WorkbookResultCache.entries(for: identities, workbook: url)
        }.value
        guard !Task.isCancelled, execution.sourceURL == url else { return }
        for (ordinal, entry) in entries {
            let runnable = runnableCells()
            let index = ordinal - 1
            guard runnable.indices.contains(index), !runnable[index].query.isRunning,
                  !runnable[index].query.hasResult else { continue }
            try? WorkbookResultCache.restore(entry, into: runnable[index].query)
        }
    }

    private func runnableCells() -> [NrqlCell] { cells.filter(\.isRunnable) }

    private func cacheIdentities() -> [WorkbookResultCache.CellIdentity] {
        runnableCells().enumerated().map {
            .init(ordinal: $0.offset + 1, sourceHash: WorkbookResultCache.sourceHash($0.element))
        }
    }

    @MainActor private static func cacheEntry(
        for cell: NrqlCell, ordinal: Int, sourceURL: URL?
    ) async {
        guard let sourceURL,
              let entry = WorkbookResultCache.snapshot(for: cell, ordinal: ordinal) else { return }
        let cacheError = await Task.detached {
            do {
                try WorkbookResultCache.store(entry, workbook: sourceURL)
                return nil as String?
            } catch {
                return error.localizedDescription
            }
        }.value
        cell.query.setCacheError(cacheError)
    }

    var focusedCell: NrqlCell? {
        cells.first { $0.id == focusedCellId }
    }

    mutating func revealCell(_ id: NrqlCell.ID) {
        guard let index = cells.firstIndex(where: { $0.id == id }) else { return }
        cells[index].isCollapsed = false
        cells[index].focusOnAppear = true
        focusedCellId = id
    }

    @discardableResult
    mutating func revealCell(title: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = cellID(title: title) else { return false }
        revealCell(id)
        return true
    }

    func cellID(title: String) -> NrqlCell.ID? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return cells.first(where: { $0.query.title == title })?.id
    }

    @discardableResult
    mutating func revealWidget(_ widgetID: UUID) -> Bool {
        let matches = cells.filter { $0.widgetID == widgetID }
        guard matches.count == 1, let cell = matches.first else { return false }
        revealCell(cell.id)
        return true
    }

    var connection: Result<NrqlConnection, Error> {
        Result {
            let configs = cells.enumerated().filter { $0.element.kind == .config }
            guard configs.count <= 1, configs.first.map({ $0.offset == 0 }) ?? true else {
                throw NrqlConnection.ConfigurationError(message: "Place a single YAML frontmatter block at the top of the document.")
            }
            guard let cell = configs.first?.element else { return NrqlConnection() }
            let text = cell.query.text
            guard NrqlCellKind.isClosedConfiguration(text) else {
                throw NrqlConnection.ConfigurationError(message: "Close the document configuration with its matching delimiter (--- for YAML frontmatter).")
            }
            return try NrqlConnection.parseDocumentConfig(cell.kind.unwrap(text))
        }
    }

    /// Adds an editable, non-runnable defaults cell without changing existing queries.
    mutating func addConfiguration() {
        if let index = cells.firstIndex(where: { $0.kind == .config }) {
            cells[index].isCollapsed = false
            cells[index].focusOnAppear = true
            focusedCellId = cells[index].id
            return
        }
        let cell = NrqlCell(text: NrqlCellKind.config.template, focusOnAppear: true)
        cells.insert(cell, at: 0)
        focusedCellId = cell.id
    }

    mutating func setDefaultApiKey(_ name: String?) throws {
        var options = try connection.get()
        options.apiKeyName = name
        try updateConfiguration(options)
    }

    mutating func setDefaultAccountIds(_ ids: [Int]?) throws {
        var options = try connection.get()
        options.accountIds = ids
        try updateConfiguration(options)
    }

    mutating func setDocumentBinding(name: String, value: String) throws {
        guard let index = cells.firstIndex(where: { $0.kind == .config }) else {
            throw NrqlConnection.ConfigurationError(message: "The document has no configuration block.")
        }
        let metadata = cells[index].configurationText
        var bindings = LuaRuntime.Variable.editableBindings(in: metadata)
        guard let bindingIndex = bindings.firstIndex(where: { $0.name == name }) else {
            throw NrqlConnection.ConfigurationError(message: "No document binding named '\(name)' exists.")
        }
        let previous = bindings[bindingIndex]
        try previous.validate(value: value)
        bindings[bindingIndex] = .init(
            name: previous.name, value: value,
            type: previous.type, options: previous.options
        )
        cells[index].configurationText = try LuaRuntime.Variable.updatingBindings(bindings, in: metadata)
    }

    private mutating func updateConfiguration(_ options: NrqlConnection) throws {
        if let index = cells.firstIndex(where: { $0.kind == .config }) {
            let existing = NrqlCellKind.config.unwrap(cells[index].query.text)
            cells[index].editorText = try options.documentConfigText(preserving: existing)
        } else if options != NrqlConnection() {
            let template = NrqlCellKind.config.unwrap(NrqlCellKind.config.template)
            let text = try options.documentConfigText(preserving: template)
            cells.insert(NrqlCell(text: NrqlCellKind.config.wrap(text)), at: 0)
        }
    }

    @discardableResult
    mutating func addCell(after id: NrqlCell.ID? = nil, kind: NrqlCellKind = .nrql) -> NrqlCell.ID {
        let cell = NrqlCell(text: kind.template, kind: kind, focusOnAppear: true)
        if let id, let index = cells.firstIndex(where: { $0.id == id }) {
            cells.insert(cell, at: index + 1)
        } else {
            cells.append(cell)
        }
        focusedCellId = cell.id
        return cell.id
    }

    @discardableResult
    mutating func addCell(before id: NrqlCell.ID, kind: NrqlCellKind = .nrql) -> NrqlCell.ID {
        let cell = NrqlCell(text: kind.template, kind: kind, focusOnAppear: true)
        cells.insert(cell, at: cells.firstIndex { $0.id == id } ?? cells.endIndex)
        focusedCellId = cell.id
        return cell.id
    }

    /// What the cell menu (and the matching main menu items) can do to a cell.
    enum CellAction: Equatable {
        case add(NrqlCellKind, above: Bool)
        case convert(NrqlCellKind)
        case duplicate, moveUp, moveDown, delete
    }

    func canPerform(_ action: CellAction, on id: NrqlCell.ID) -> Bool {
        guard let index = cells.firstIndex(where: { $0.id == id }) else { return false }
        switch action {
        case .moveUp: return index > 0
        case .moveDown: return index < cells.count - 1
        case .convert(let kind): return cells[index].kind != kind
        case .duplicate: return cells[index].kind != .config
        default: return true
        }
    }

    mutating func perform(_ action: CellAction, on id: NrqlCell.ID) {
        guard canPerform(action, on: id), let index = cells.firstIndex(where: { $0.id == id }) else { return }
        switch action {
        case .add(let kind, let above):
            if above { addCell(before: id, kind: kind) } else { addCell(after: id, kind: kind) }
        case .moveUp: cells.swapAt(index, index - 1)
        case .moveDown: cells.swapAt(index, index + 1)
        case .convert(let kind): cells[index].convert(to: kind)
        case .duplicate:
            let original = cells[index]
            var copy = NrqlCell(text: original.query.text, kind: original.kind, focusOnAppear: true)
            if copy.widgetID != nil {
                copy.configurationText = NrqlCellSource.updating("widget-id", values: [], in: copy.configurationText)
                if copy.configurationText.isEmpty, copy.kind != .markdown { copy.removeConfiguration() }
            }
            if copy.kind != .markdown {
                var configuration = NrqlCellSource.updating(
                    "title", values: [original.query.title + " (copy)"], in: copy.configurationText
                )
                var usedNames = Set(cells.flatMap(\.query.resultNames))
                func copyName(_ original: String) -> String {
                    let base = original + "_copy"
                    var name = base
                    var suffix = 2
                    while usedNames.contains(name) {
                        name = "\(base)\(suffix)"
                        suffix += 1
                    }
                    usedNames.insert(name)
                    return name
                }
                if let name = try? NrqlCellSource.resultName(in: configuration) {
                    configuration = NrqlCellSource.updating("var", values: [copyName(name)], in: configuration)
                }
                if copy.kind == .nerdgraph {
                    let extractions = NerdgraphCellSource(stored: original.query.text).extractionBindings.map {
                        LuaRuntime.Variable(name: copyName($0.name), expression: $0.expression, value: $0.value)
                    }
                    configuration = (try? NerdgraphCellSource.updatingExtractions(extractions, in: configuration))
                        ?? configuration
                }
                copy.configurationText = configuration
            }
            cells.insert(copy, at: index + 1)
            focusedCellId = copy.id
        case .delete: removeCell(id)
        }
    }

    mutating func removeCell(_ id: NrqlCell.ID) {
        cells.removeAll { $0.id == id }
        if focusedCellId == id { focusedCellId = nil }
    }

    /// Named results of cells that have run, for `{{ }}` expressions to read.
    var priorResults: [LuaRuntime.PriorResult] { Self.priorResults(in: cells) }

    private static func priorResults(in cells: [NrqlCell]) -> [LuaRuntime.PriorResult] {
        cells.flatMap(\.query.namedResults)
    }

    func markdownText(for cell: NrqlCell, profiles: NerdgraphProfiles.Settings? = nil) throws -> String {
        let text = cell.editorText
        guard NrqlInterpolation.containsPlaceholders(text) else { return text }
        let config = try connection.get().effectiveConfiguration(profiles: profiles ?? NerdgraphProfiles.shared.load())
        return try NrqlInterpolation.expand(text, results: priorResults, config: config)
    }

    /// Hides or shows code and document config; Markdown cells have nothing to collapse.
    mutating func setAllCollapsed(_ collapsed: Bool) {
        for index in cells.indices where cells[index].kind != .markdown {
            cells[index].isCollapsed = collapsed
        }
    }

    /// What a Lua expression in the given cell can read from the other cells.
#if !WORKBOOK_WIDGET
    func completionScope(excluding id: NrqlCell.ID) -> LuaCompletion.Scope {
        let others = cells.filter { $0.id != id && $0.kind != .markdown }
        return LuaCompletion.Scope(
            names: others.flatMap(\.query.resultNames),
            results: Self.priorResults(in: others),
            variables: (try? connection.get().variables.map(\.name)) ?? [],
            revision: others.map { "\($0.id):\($0.query.text):\($0.query.loadedAt?.timeIntervalSince1970 ?? 0):\($0.query.hasResult)" }.joined()
        )
    }
#endif

    /// Runs every query, each after the ones it reads.
    @discardableResult
    @MainActor mutating func runAllQueries(
        exportPolicy: ResultExporter.AuthorizationPolicy = .interactive
    ) -> Task<Void, Never> {
        let all = cells
        let roots = all.filter { $0.isRunnable && !$0.query.isRunning }
        return run(
            NrqlDependencies.plan(for: roots, in: all, includeFinished: true),
            in: all, exportPolicy: exportPolicy
        )
    }

    @MainActor func clearResults() {
        for task in execution.tasks.values { task.cancel() }
        execution.tasks.removeAll()
        for cell in cells { cell.query.clearResults() }
    }

    @MainActor mutating func runFocusedQuery() {
        guard let id = focusedCellId else { return }
        runCell(id)
    }

    /// Runs a cell, first refreshing any missing or stale results it reads.
    @discardableResult
    @MainActor mutating func runCell(
        _ id: NrqlCell.ID,
        exportPolicy: ResultExporter.AuthorizationPolicy = .interactive
    ) -> Task<Void, Never>? {
        guard let cell = cells.first(where: { $0.id == id }), cell.isRunnable else { return nil }
        do {
            let stale = try staleCellIds(profiles: NerdgraphProfiles.shared.load())
            return run(
                NrqlDependencies.plan(for: [cell], in: cells, includeFinished: false, stale: stale),
                in: cells, exportPolicy: exportPolicy
            )
        } catch {
            cell.query.setState(
                .failed("Connection profile settings: \(error.localizedDescription)")
            )
            return Task {}
        }
    }

    /// Results from a different connection, plus their transitive readers.
    func staleCellIds(profiles: NerdgraphProfiles.Settings) -> Set<NrqlCell.ID> {
        var invalidated = Set<NrqlCell.ID>()
        for cell in cells {
            if cell.query.resultCacheIsStale {
                invalidated.insert(cell.id)
            }
            if cell.kind == .nerdgraph, cell.query.hasResult, cell.query.executedNrql != nil {
                do {
                    if let bindings = cell.query.executedBindings,
                       try bindings != NerdgraphCellSource(stored: cell.query.text).resultBindings() {
                        invalidated.insert(cell.id)
                    }
                } catch {
                    invalidated.insert(cell.id)
                }
            }
            if let loaded = cell.query.loadedDocumentConfig {
                do {
                    if try connection.get().effectiveConfiguration(profiles: profiles) != loaded {
                        invalidated.insert(cell.id)
                    }
                } catch {
                    invalidated.insert(cell.id)
                }
            }
            guard cell.kind == .nrql || cell.kind == .nerdgraph, let loaded = cell.query.loadedConnection else { continue }
            do {
                let metadata = NrqlCellSource(stored: cell.query.text).configuration ?? ""
                let current = try NrqlConnection.parse(metadata)
                    .inheriting(connection.get())
                    .snapshot(profiles: profiles, requiresAccounts: cell.kind != .nerdgraph)
                if current != loaded { invalidated.insert(cell.id) }
            } catch {
                // Invalid routing cannot reproduce a cached result; running the cell reports the error.
                invalidated.insert(cell.id)
            }
        }
        return NrqlDependencies.staleCells(in: cells, invalidated: invalidated)
    }

    /// Cells that read a result from further down the document.
    var readingBelowCellIds: Set<NrqlCell.ID> { NrqlDependencies.cellsReadingBelow(in: cells) }

    /// The cells that running this one would run first.
    func pendingDependencies(for id: NrqlCell.ID, stale: Set<NrqlCell.ID>) -> [NrqlCell] {
        guard let cell = cells.first(where: { $0.id == id }) else { return [] }
        return NrqlDependencies.plan(
            for: [cell], in: cells, includeFinished: false, stale: stale
        ).filter { $0.id != id }
    }

    @discardableResult
    @MainActor mutating private func run(
        _ order: [NrqlCell], in all: [NrqlCell],
        exportPolicy: ResultExporter.AuthorizationPolicy
    ) -> Task<Void, Never> {
        let connection = connection
        let execution = execution
        let workingDirectory = execution.workingDirectory
        let sourceURL = execution.sourceURL
        #if !WORKBOOK_WIDGET
        let exportPlans = ResultExporter.plans(
            for: order, workbook: sourceURL, policy: exportPolicy
        )
        for plan in exportPlans {
            guard let index = cells.firstIndex(where: { $0.id == plan.cellID }) else { continue }
            do {
                let updated = try ResultExporter.updating(
                    plan.configuration, in: cells[index].configurationText
                )
                if updated != cells[index].configurationText {
                    cells[index].configurationText = updated
                }
            } catch {
                cells[index].query.setResultExportStatus(
                    path: plan.configuration.path, writtenAt: nil, error: error.localizedDescription
                )
            }
        }
        #endif
        let id = UUID()
        let task = Task {
            defer { execution.tasks[id] = nil }
            for cell in order {
                guard !Task.isCancelled else { return }
                do {
                    let defaults = try connection.get()
                    await cell.query.getData(
                        results: Self.priorResults(in: all), defaults: defaults,
                        workingDirectory: workingDirectory
                    )
                    let ordinal = all.filter(\.isRunnable).firstIndex(where: { $0.id == cell.id })
                        .map { $0 + 1 }
                    if let ordinal {
                        await Self.cacheEntry(for: cell, ordinal: ordinal, sourceURL: sourceURL)
                    }
                    guard cell.query.hasResult else { continue }
                    #if !WORKBOOK_WIDGET
                    if let plan = exportPlans.first(where: { $0.cellID == cell.id }) {
                        await ResultExporter.export(plan, query: cell.query)
                    } else if exportPolicy == .authorizedOnly,
                              let configuration = try? ResultExporter.configuration(
                                  in: cell.configurationText
                              ),
                              configuration.update {
                        cell.query.setResultExportStatus(
                            path: configuration.path,
                            writtenAt: nil,
                            error: ResultExporter.ExportError.authorizationRequired.localizedDescription
                        )
                    }
                    #endif
                } catch {
                    guard !Task.isCancelled else { return }
                    cell.query.setState(.failed(error.localizedDescription))
                    let ordinal = all.filter(\.isRunnable).firstIndex(where: { $0.id == cell.id })
                        .map { $0 + 1 }
                    if let ordinal {
                        await Self.cacheEntry(for: cell, ordinal: ordinal, sourceURL: sourceURL)
                    }
                }
            }
        }
        execution.tasks[id] = task
        return task
    }
}
