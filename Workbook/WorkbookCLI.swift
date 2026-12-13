#if !WORKBOOK_WIDGET
import AppKit
import Darwin
import Foundation

enum WorkbookCLI {
    enum ExitStatus: Int32 {
        case success = 0
        case usage = 2
        case workbook = 3
        case credentials = 4
        case execution = 5
        case output = 6
        case interrupted = 130
    }

    enum Command: Equatable {
        case help
        case version
        case inspect(workbook: String, json: Bool)
        case run(RunOptions)
    }

    struct RunOptions: Equatable {
        var workbook: String
        var cellSelector: String?
        var format: ResultExporter.Format?
        var output: String?
        var jsonSummary: Bool
        var recurringExports: Bool
    }

    struct CommandError: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    static let usage = """
        Usage:
          nrstatus workbook inspect <workbook> [--json]
          nrstatus workbook run <workbook> [--json] [--no-recurring-exports]
          nrstatus workbook run <workbook> --cell <ordinal-or-title> [--format <format>]
                                  [--output <path-or->] [--no-recurring-exports]

        Options:
          --cell <ordinal-or-title>  Select a cell by 1-based ordinal or unique title
          --format <format>          csv, tsv, json, txt, png, or pdf
          --output <path-or->        Write a selected-cell result to a file or stdout
          --json                     JSON inspection or full-run summary
          --no-recurring-exports     Do not process configured recurring exports
          --version                  Show the nrstatus version
          --help                     Show this help
        """

    static func parse(_ arguments: [String]) throws -> Command {
        let arguments = arguments
        guard let first = arguments.first else { return .help }
        if first == "--help" || first == "-h", arguments.count == 1 { return .help }
        if first == "--version", arguments.count == 1 { return .version }
        guard first == "workbook", arguments.count >= 2 else {
            throw CommandError(message: "Expected 'workbook inspect' or 'workbook run'.")
        }
        let action = arguments[1]
        let options = Array(arguments.dropFirst(2))
        switch action {
        case "inspect":
            let parsed = try parseOptions(options, allowed: [.json])
            guard parsed.positionals.count == 1 else {
                throw CommandError(message: "inspect requires exactly one workbook path.")
            }
            return .inspect(workbook: parsed.positionals[0], json: parsed.json)
        case "run":
            let parsed = try parseOptions(
                options, allowed: [.json, .cell, .format, .output, .noRecurringExports]
            )
            guard parsed.positionals.count == 1 else {
                throw CommandError(message: "run requires exactly one workbook path.")
            }
            if parsed.cell == nil, parsed.format != nil || parsed.output != nil {
                throw CommandError(message: "--format and --output require --cell.")
            }
            if parsed.cell != nil && parsed.json {
                throw CommandError(message: "--json is a full-run summary option; use --format json with --cell.")
            }
            let format = try parsed.format.map {
                guard let format = ResultExporter.Format(rawValue: $0.lowercased()) else {
                    throw CommandError(message: "Unsupported format '\($0)'.")
                }
                return format
            }
            return .run(.init(
                workbook: parsed.positionals[0], cellSelector: parsed.cell,
                format: format, output: parsed.output, jsonSummary: parsed.json,
                recurringExports: !parsed.noRecurringExports
            ))
        default:
            throw CommandError(message: "Unknown workbook command '\(action)'.")
        }
    }

    @MainActor static func invoke(arguments: [String]) async -> ExitStatus {
        do {
            let command: Command
            do {
                command = try parse(arguments)
            } catch {
                writeError(error.localizedDescription)
                writeError(usage)
                return .usage
            }
            switch command {
            case .help:
                writeOutput(Data((usage + "\n").utf8))
                return .success
            case .version:
                let version = NRStatusRuntime.appBundle.object(
                    forInfoDictionaryKey: "CFBundleShortVersionString"
                ) as? String ?? "unknown"
                writeOutput(Data((version + "\n").utf8))
                return .success
            case .inspect(let workbook, let json):
                return try await inspect(workbookPath: workbook, json: json)
            case .run(let options):
                return try await run(options)
            }
        } catch let error as CLIError {
            writeError(error.message)
            return error.status
        } catch {
            writeError(error.localizedDescription)
            return .workbook
        }
    }

    @MainActor private static func inspect(workbookPath: String, json: Bool) async throws -> ExitStatus {
        let loaded = try await loadWorkbook(
            at: workbookPath, readOnlyInspection: true
        )
        var inspection = [CellInspection]()
        for (index, cell) in loaded.document.cells.enumerated() {
            let references = NrqlDependencies.referencedNames(by: cell)
            let referencedTableNames = cell.kind == .sql
                ? Set(loaded.document.cells.flatMap(\.query.resultNames).filter {
                    SQLSyntax.references($0, in: cell.query.nrql)
                })
                : []
            let referencedNames = references.union(referencedTableNames)
            let dependencies = NrqlDependencies.dependencies(
                of: cell, in: loaded.document.cells
            ).flatMap { dependency in
                dependency.query.resultNames.filter(referencedNames.contains)
            }.sorted()
            let cache = cell.isRunnable
                ? cacheInspection(
                    cell: cell,
                    diagnostic: loaded.cacheDiagnostics[cell.id] ?? .missing,
                    staleCells: loaded.staleCells
                )
                : nil
            let recurring: RecurringExportInspection?
            if let configuration = try ResultExporter.configuration(in: cell.configurationText),
               configuration.update {
                recurring = .init(
                    format: configuration.format.rawValue,
                    path: configuration.path,
                    authorized: ResultExporter.authorizedDestination(
                        configuration, workbook: loaded.url,
                        migratingDefaults: false
                    ) != nil
                )
            } else {
                recurring = nil
            }
            inspection.append(.init(
                ordinal: index + 1,
                kind: cell.kind.rawValue,
                title: cell.query.title,
                runnable: cell.isRunnable,
                resultName: cell.query.resultNames.first,
                dependencies: dependencies,
                cache: cache,
                resultExport: recurring
            ))
        }
        let result = WorkbookInspection(workbook: loaded.url.path, cells: inspection)
        if json {
            writeOutput(try encodedJSON(result))
        } else {
            var lines = [
                "ORDINAL  KIND       RUN  TITLE                                     RESULT          CACHE       EXPORT      DEPENDENCIES"
            ]
            for cell in inspection {
                let cache = cell.cache?.status ?? "-"
                let export = cell.resultExport.map {
                    "\($0.format):\($0.path)\($0.authorized ? "" : " (needs authorization)")"
                } ?? "-"
                lines.append(
                    String(
                        format: "%-8d %-10@ %-4@ %-40@ %-14@ %-11@ %-11@ %@",
                        cell.ordinal, shorten(cell.kind, to: 10) as NSString,
                        (cell.runnable ? "yes" : "no") as NSString,
                        shorten(cell.title, to: 40) as NSString,
                        shorten(cell.resultName ?? "-", to: 14) as NSString,
                        shorten(cache, to: 11) as NSString,
                        shorten(export, to: 11) as NSString,
                        cell.dependencies.isEmpty ? "-" : cell.dependencies.joined(separator: ", ")
                    )
                )
            }
            writeOutput(Data((lines.joined(separator: "\n") + "\n").utf8))
        }
        return .success
    }

    @MainActor private static func run(_ options: RunOptions) async throws -> ExitStatus {
        let loaded = try await loadWorkbook(at: options.workbook)
        var document = loaded.document
        let policy: ResultExporter.AuthorizationPolicy = options.recurringExports
            ? .authorizedOnly : .disabled
        if let selector = options.cellSelector {
            let cell = try selectCell(selector, in: document)
            let executionStartedAt = Date()
            let task = document.runCell(cell.id, exportPolicy: policy)
            await task?.value
            if let error = firstExecutionFailure(
                in: document, since: executionStartedAt
            ) {
                throw error
            }
            let selected = document.cells.first { $0.id == cell.id }!
            let format = try selectedFormat(options.format, output: options.output, for: selected.query)
            if format == .png || format == .pdf {
                _ = NSApplication.shared
            }
            let payload: Data
            do {
                payload = textTerminated(
                    try ResultExporter.data(for: selected.query, format: format),
                    format: format
                )
            } catch {
                throw CLIError(
                    .output,
                    "Could not serialize \(selected.query.title) as \(format.rawValue): \(error.localizedDescription)"
                )
            }
            if let output = options.output, output != "-" {
                let url = URL(
                    fileURLWithPath: output,
                    relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                ).standardizedFileURL
                do {
                    try await ResultExporter.write(data: payload, to: url)
                } catch {
                    throw CLIError(.output, "Could not write '\(url.path)': \(error.localizedDescription)")
                }
            } else {
                writeOutput(payload)
            }
            if let (title, error) = exportFailure(in: document, since: executionStartedAt) {
                writeError("\(title): recurring export failed: \(error)")
                return .output
            }
            return .success
        }

        let startedAt = Date()
        await document.runAllQueries(exportPolicy: policy).value
        let finishedAt = Date()
        let cells = try loaded.document.cells.indices.filter {
            loaded.document.cells[$0].isRunnable
        }.map { index in
            try runSummary(for: document.cells[index], ordinal: index + 1)
        }
        let status = runSummaryStatus(for: cells)
        let summary = RunSummary(
            workbook: loaded.url.path, startedAt: startedAt, finishedAt: finishedAt,
            status: status.rawValue, cells: cells
        )
        if options.jsonSummary {
            writeOutput(try encodedJSON(summary))
        } else {
            writeOutput(Data(humanRunSummary(summary).utf8))
        }
        return status
    }

    @MainActor static func selectCell(
        _ selector: String, in document: NRQL_EditorDocument
    ) throws -> NrqlCell {
        let selected: NrqlCell
        if selector.allSatisfy(\.isNumber), let ordinal = Int(selector) {
            guard document.cells.indices.contains(ordinal - 1) else {
                throw CLIError(.usage, "Cell ordinal \(ordinal) does not exist.")
            }
            selected = document.cells[ordinal - 1]
        } else {
            let matches = document.cells.filter {
                $0.isRunnable && $0.query.title == selector
            }
            if matches.count != 1 {
                let message = matches.isEmpty
                    ? "No runnable cell has the exact title '\(selector)'."
                    : "Cell title '\(selector)' matches ordinals "
                        + matches.compactMap { cell in
                            document.cells.firstIndex(where: { $0.id == cell.id }).map { String($0 + 1) }
                        }.joined(separator: ", ")
                        + "; select one by ordinal."
                throw CLIError(.usage, message)
            }
            selected = matches[0]
        }
        guard selected.isRunnable else {
            throw CLIError(.usage, "The selected cell '\(selector)' is not runnable.")
        }
        return selected
    }

    @MainActor private static func loadWorkbook(
        at path: String, readOnlyInspection: Bool = false
    ) async throws -> (
        document: NRQL_EditorDocument, url: URL,
        cacheDiagnostics: [NrqlCell.ID: WorkbookResultCache.Diagnostic],
        staleCells: Set<NrqlCell.ID>
    ) {
        let url = URL(fileURLWithPath: path, relativeTo: URL(
            fileURLWithPath: FileManager.default.currentDirectoryPath
        )).standardizedFileURL
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw CLIError(.workbook, "Workbook is not readable: \(url.path)")
        }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw CLIError(.workbook, "Could not read workbook '\(url.path)': \(error.localizedDescription)")
        }
        let document = NRQL_EditorDocument(text: text)
        do {
            _ = try document.connection.get()
        } catch {
            throw CLIError(.workbook, "Invalid workbook configuration: \(error.localizedDescription)")
        }
        var runnableOrdinal = 0
        let cacheDiagnostics = Dictionary(uniqueKeysWithValues: document.cells.compactMap {
            cell -> (NrqlCell.ID, WorkbookResultCache.Diagnostic)? in
            guard cell.isRunnable else { return nil }
            runnableOrdinal += 1
            return (
                cell.id,
                WorkbookResultCache.diagnostic(
                    for: .init(
                        ordinal: runnableOrdinal,
                        sourceHash: WorkbookResultCache.sourceHash(cell)
                    ),
                    workbook: url,
                    migratingDefaults: !readOnlyInspection
                )
            )
        })
        document.useSourceURL(url, restoreAsynchronously: false)
        for cell in document.cells {
            guard case .readable(let entry) = cacheDiagnostics[cell.id] else { continue }
            try? WorkbookResultCache.restore(entry, into: cell.query)
        }
        let staleCells: Set<NrqlCell.ID>
        do {
            staleCells = try document.staleCellIds(
                profiles: NerdgraphProfiles.shared.load(
                    migratingLegacy: !readOnlyInspection
                )
            )
        } catch {
            staleCells = Set(cacheDiagnostics.compactMap {
                if case .readable = $0.value { return $0.key }
                return nil
            })
        }
        return (document, url, cacheDiagnostics, staleCells)
    }

    @MainActor private static func selectedFormat(
        _ explicit: ResultExporter.Format?, output: String?, for query: NrqlQuery
    ) throws -> ResultExporter.Format {
        if let explicit { return explicit }
        if let output, output != "-", let format = ResultExporter.Format(
            rawValue: URL(fileURLWithPath: output).pathExtension.lowercased()
        ) {
            return format
        }
        return query.displayedConsole != nil ? .txt : .json
    }

    @MainActor private static func runSummary(
        for cell: NrqlCell, ordinal: Int
    ) throws -> CellRunSummary {
        let query = cell.query
        let state: String
        let error: String?
        switch query.state {
        case .loaded, .sqlLoaded, .jsonLoaded, .consoleLoaded:
            state = "success"
            error = nil
        case .failed(let message):
            state = "failed"
            error = message
        case .running:
            state = "running"
            error = "Cell is still running."
        case .idle:
            state = "skipped"
            error = "Cell did not run."
        }

        let rows: Int?
        let columns: Int?
        let lines: Int?
        let byteCount: Int?
        if state == "success" {
            if case .sqlLoaded(let result) = query.state {
                rows = result.rowCount
                columns = result.columnNames.count
            } else {
                rows = query.resultRowCount
                columns = query.resultContainer.map { container in
                    container.fieldNames.count
                        + (container.isTimeseries || container.isEvents ? 1 : 0)
                        + (container.isFaceted || container.isMultiFaceted ? 1 : 0)
                }
            }
            lines = query.displayedConsole?.count
            let format: ResultExporter.Format = query.displayedConsole != nil ? .txt : .json
            byteCount = try? ResultExporter.data(for: query, format: format).count
        } else {
            rows = nil
            columns = nil
            lines = nil
            byteCount = nil
        }
        let shape: String?
        if case .jsonLoaded(let value) = query.state {
            shape = jsonShape(value)
        } else if lines != nil {
            shape = "text"
        } else if state == "success" {
            shape = "table"
        } else {
            shape = nil
        }
        return .init(
            ordinal: ordinal,
            title: query.title,
            kind: cell.kind.rawValue,
            state: state,
            duration: query.runStartedAt.flatMap { startedAt in
                query.loadedAt.map { max(0, $0.timeIntervalSince(startedAt)) }
            } ?? query.runStartedAt.map { startedAt in
                max(0, Date().timeIntervalSince(startedAt))
            },
            shape: shape,
            rows: rows,
            columns: columns,
            lines: lines,
            bytes: byteCount,
            cache: cacheSummary(for: query),
            resultExport: exportSummary(for: cell),
            error: error
        )
    }

    private static func runSummaryStatus(for cells: [CellRunSummary]) -> ExitStatus {
        if cells.contains(where: { $0.error.map { !isCredentialFailure($0) } == true }) {
            return .execution
        }
        if cells.contains(where: { $0.error != nil }) { return .credentials }
        if cells.contains(where: { $0.resultExport.hasPrefix("failed:") }) { return .output }
        return .success
    }

    @MainActor private static func firstExecutionFailure(
        in document: NRQL_EditorDocument, since: Date
    ) -> CLIError? {
        let failures = document.cells.compactMap { cell -> (String, Bool)? in
            guard cell.query.runStartedAt.map({ $0 >= since }) == true
                    || cell.query.lastExecutionErrorAt.map({ $0 >= since }) == true,
                  let error = cell.query.errorMessage else { return nil }
            return ("\(cell.query.title): \(error)", isCredentialFailure(error))
        }
        guard !failures.isEmpty else { return nil }
        let hasExecutionFailure = failures.contains { !$0.1 }
        return CLIError(
            hasExecutionFailure ? .execution : .credentials,
            failures.map(\.0).joined(separator: "\n")
        )
    }

    @MainActor private static func exportFailure(
        in document: NRQL_EditorDocument, since: Date
    ) -> (String, String)? {
        document.cells.compactMap { cell -> (String, String)? in
            guard cell.query.runStartedAt.map({ $0 >= since }) == true,
                  let error = cell.query.resultExportError else { return nil }
            return (cell.query.title, error)
        }.first
    }

    private static func isCredentialFailure(_ message: String) -> Bool {
        let lowercase = message.lowercased()
        return lowercase.contains("api key") || lowercase.contains("keychain")
            || lowercase.contains("selected key") || lowercase.contains("account id")
            || lowercase.contains("preferred accounts") || lowercase.contains("profile")
    }

    private static func jsonShape(_ value: JSONValue) -> String {
        switch value {
        case .object: "object"
        case .array: "array"
        case .string: "string"
        case .number: "number"
        case .bool: "boolean"
        case .null: "null"
        }
    }

    private static func cacheInspection(
        cell: NrqlCell, diagnostic: WorkbookResultCache.Diagnostic,
        staleCells: Set<NrqlCell.ID>
    ) -> CacheInspection {
        switch diagnostic {
        case .disabled:
            return .init(status: "disabled", executedAt: nil, error: nil)
        case .missing:
            return .init(status: "missing", executedAt: nil, error: nil)
        case .unreadable:
            return .init(
                status: "unreadable",
                executedAt: nil,
                error: "Cached result data is unreadable."
            )
        case .readable(let entry):
            return .init(
                status: staleCells.contains(cell.id) || cell.query.resultCacheIsStale
                    ? "out-of-date" : "cached",
                executedAt: entry.executedAt,
                error: cell.query.cacheError
            )
        }
    }

    private static func cacheSummary(for query: NrqlQuery) -> String {
        guard WorkbookResultCache.Settings.isEnabled else { return "disabled" }
        if let error = query.cacheError { return "failed: \(error)" }
        return query.resultIsCached ? "cached" : "updated"
    }

    private static func exportSummary(for cell: NrqlCell) -> String {
        if let error = cell.query.resultExportError { return "failed: \(error)" }
        guard let path = cell.query.resultExportPath else { return "none" }
        return path
    }

    private static func textTerminated(
        _ data: Data, format: ResultExporter.Format
    ) -> Data {
        guard format != .png, format != .pdf,
              data.last != 0x0A else { return data }
        return data + Data([0x0A])
    }

    private static func encodedJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value) + Data([0x0A])
    }

    private static func humanRunSummary(_ summary: RunSummary) -> String {
        let color = terminalSupportsColor
        let bold = color ? "\u{1B}[1m" : ""
        let dim = color ? "\u{1B}[2m" : ""
        let cyan = color ? "\u{1B}[36m" : ""
        let reset = color ? "\u{1B}[0m" : ""
        let failed = summary.cells.filter { $0.state == "failed" }.count
        let elapsed = summary.finishedAt.timeIntervalSince(summary.startedAt)
        var lines = [
            "\(bold)Workbook\(reset)  \(summary.workbook)",
            "\(bold)Run\(reset)       \(summary.cells.count) cells  ·  "
                + "\(failed) failed  ·  \(formattedDuration(elapsed))",
            "",
        ]
        for cell in summary.cells {
            let stateColor = color
                ? (cell.state == "success" ? "\u{1B}[32m" : "\u{1B}[31m")
                : ""
            lines.append(
                "\(stateColor)\(cell.state.uppercased())\(reset)  "
                    + "\(bold)\(cyan)[\(cell.ordinal)] \(cell.title)\(reset)"
            )
            if let duration = cell.duration {
                lines.append("  \(dim)Duration\(reset)  \(formattedDuration(duration))")
            }
            if let detail = resultDetail(for: cell) {
                lines.append("  \(dim)Result\(reset)    \(detail)")
            }
            lines.append("  \(dim)Cache\(reset)     \(cell.cache)")
            lines.append("  \(dim)Export\(reset)    \(cell.resultExport)")
            if let error = cell.error {
                lines.append("  \(dim)Error\(reset)     \(stateColor)\(error)\(reset)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    private static var terminalSupportsColor: Bool {
        guard ProcessInfo.processInfo.environment["NO_COLOR"] == nil,
              ProcessInfo.processInfo.environment["TERM"]?.lowercased() != "dumb"
        else { return false }
        return isatty(FileHandle.standardOutput.fileDescriptor) == 1
    }

    private static func formattedDuration(_ value: TimeInterval) -> String {
        if value < 1 {
            return "\(Int((value * 1000).rounded())) ms"
        }
        return String(format: "%.2f s", value)
    }

    private static func resultDetail(for cell: CellRunSummary) -> String? {
        let values = [
            cell.shape,
            cell.rows.map { "\($0) \($0 == 1 ? "row" : "rows")" },
            cell.columns.map { "\($0) \($0 == 1 ? "column" : "columns")" },
            cell.lines.map { "\($0) \($0 == 1 ? "line" : "lines")" },
            cell.bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) },
        ].compactMap { $0 }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    static func writeOutput(_ data: Data) {
        FileHandle.standardOutput.write(data)
    }

    static func writeError(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    private static func shorten(_ value: String, to length: Int) -> String {
        guard value.count > length else { return value }
        return String(value.prefix(length - 1)) + "…"
    }
}

private extension WorkbookCLI {
    enum AllowedOption: Hashable {
        case json, cell, format, output, noRecurringExports
    }

    struct ParsedOptions {
        var positionals: [String] = []
        var json = false
        var cell: String?
        var format: String?
        var output: String?
        var noRecurringExports = false
    }

    static func parseOptions(
        _ arguments: [String], allowed: Set<AllowedOption>
    ) throws -> ParsedOptions {
        var parsed = ParsedOptions()
        var index = 0
        var parseOptions = true
        while index < arguments.count {
            let argument = arguments[index]
            guard parseOptions else {
                parsed.positionals.append(argument)
                index += 1
                continue
            }
            switch argument {
            case "--":
                parseOptions = false
            case "--json":
                guard allowed.contains(.json) else { throw WorkbookCLI.CommandError(message: "Unexpected option --json.") }
                guard !parsed.json else { throw WorkbookCLI.CommandError(message: "Option --json was supplied more than once.") }
                parsed.json = true
            case "--no-recurring-exports":
                guard allowed.contains(.noRecurringExports) else {
                    throw WorkbookCLI.CommandError(message: "Unexpected option --no-recurring-exports.")
                }
                guard !parsed.noRecurringExports else {
                    throw WorkbookCLI.CommandError(message: "Option --no-recurring-exports was supplied more than once.")
                }
                parsed.noRecurringExports = true
            case "--cell", "--format", "--output":
                let option: AllowedOption = argument == "--cell" ? .cell : argument == "--format" ? .format : .output
                guard allowed.contains(option), index + 1 < arguments.count else {
                    throw WorkbookCLI.CommandError(message: "Missing value for \(argument).")
                }
                index += 1
                let value = arguments[index]
                switch option {
                case .cell:
                    guard parsed.cell == nil else {
                        throw WorkbookCLI.CommandError(message: "Option --cell was supplied more than once.")
                    }
                    parsed.cell = value
                case .format:
                    guard parsed.format == nil else {
                        throw WorkbookCLI.CommandError(message: "Option --format was supplied more than once.")
                    }
                    parsed.format = value
                case .output:
                    guard parsed.output == nil else {
                        throw WorkbookCLI.CommandError(message: "Option --output was supplied more than once.")
                    }
                    parsed.output = value
                default: break
                }
            default:
                guard !argument.hasPrefix("-") || argument == "-" else {
                    throw WorkbookCLI.CommandError(message: "Unknown option '\(argument)'.")
                }
                parsed.positionals.append(argument)
            }
            index += 1
        }
        return parsed
    }
}

private struct CLIError: Error {
    let status: WorkbookCLI.ExitStatus
    let message: String

    init(_ status: WorkbookCLI.ExitStatus, _ message: String) {
        self.status = status
        self.message = message
    }
}

private struct WorkbookInspection: Codable {
    let workbook: String
    let cells: [CellInspection]
}

private struct CellInspection: Codable {
    let ordinal: Int
    let kind: String
    let title: String
    let runnable: Bool
    let resultName: String?
    let dependencies: [String]
    let cache: CacheInspection?
    let resultExport: RecurringExportInspection?
}

private struct CacheInspection: Codable {
    let status: String
    let executedAt: Date?
    let error: String?
}

private struct RecurringExportInspection: Codable {
    let format: String
    let path: String
    let authorized: Bool
}

private struct RunSummary: Codable {
    let workbook: String
    let startedAt: Date
    let finishedAt: Date
    let status: Int32
    let cells: [CellRunSummary]
}

private struct CellRunSummary: Codable {
    let ordinal: Int
    let title: String
    let kind: String
    let state: String
    let duration: TimeInterval?
    let shape: String?
    let rows: Int?
    let columns: Int?
    let lines: Int?
    let bytes: Int?
    let cache: String
    let resultExport: String
    let error: String?
}
#endif
