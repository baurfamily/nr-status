import AppKit
import Foundation
import UniformTypeIdentifiers

enum ResultExporter {
    enum Format: String, Codable, CaseIterable {
        case csv, tsv, txt

        var contentType: UTType {
            switch self {
            case .csv: .commaSeparatedText
            case .tsv: .tabSeparatedText
            case .txt: .plainText
            }
        }
    }

    struct Configuration: Codable, Sendable, Equatable {
        var format: Format
        var path: String
        var update: Bool

        func destination(for workbook: URL) -> URL {
            if path.hasPrefix("/") {
                return URL(fileURLWithPath: path)
            }
            return workbook.deletingLastPathComponent()
                .appendingPathComponent(path)
                .standardizedFileURL
        }
    }

    struct SaveResult: Sendable {
        let recurringConfiguration: Configuration?
    }

    struct Plan: Sendable {
        let cellID: UUID
        let configuration: Configuration
        let destination: URL
    }

    private struct Grant: Codable {
        let workbookPath: String
        let destinationPath: String
        let bookmark: Data
    }

    private static let grantsKey = "resultExportGrants"

    enum ExportError: LocalizedError {
        case notTabular
        case noConsoleText
        case authorizationRequired
        case unsupportedFormat

        var errorDescription: String? {
            switch self {
            case .notTabular: "The current result is not tabular."
            case .noConsoleText: "The Lua cell has no plain-text console output."
            case .authorizationRequired: "Choose or approve the export destination before writing."
            case .unsupportedFormat: "That format is not supported for this result."
            }
        }
    }

    static func configuration(in text: String) throws -> Configuration? {
        guard let mapping = try ConfigurationYAML(text).mapping("result-export"),
              let format = mapping["format"].flatMap(Format.init(rawValue:)),
              let path = mapping["path"], !path.isEmpty
        else { return nil }
        return .init(format: format, path: path, update: mapping["update"] == "true")
    }

    static func updating(_ configuration: Configuration?, in text: String) throws -> String {
        try ConfigurationYAML(text).updating(
            "result-export",
            mapping: configuration.map {
                [
                    ("format", $0.format.rawValue),
                    ("path", $0.path),
                    ("update", $0.update ? "true" : "false"),
                ]
            } ?? []
        )
    }

    static func formats(for query: NrqlQuery) -> [Format] {
        if query.kind == .lua, query.displayedConsole != nil { return [.txt, .csv, .tsv] }
        if case .sqlLoaded = query.state { return [.csv, .tsv] }
        return query.resultContainer != nil ? [.csv, .tsv] : []
    }

    static func data(for query: NrqlQuery, format: Format) throws -> Data {
        switch format {
        case .txt:
            guard let output = query.displayedConsole else { throw ExportError.noConsoleText }
            return Data(output.joined(separator: "\n").utf8)
        case .csv, .tsv:
            let table: [[String]]
            if case .sqlLoaded(let result) = query.state {
                table = [result.columnNames] + (0..<result.rowCount).map { row in
                    result.columnNames.indices.map { result.copiedValue(row: row, column: $0) }
                }
            } else if let container = query.resultContainer {
                let hasTimestamp = container.isTimeseries || container.isEvents
                let hasFacet = container.isFaceted || container.isMultiFaceted
                let fields = container.fieldNames
                let header = (hasTimestamp ? ["Timestamp"] : [])
                    + (hasFacet ? ["Facet"] : [])
                    + fields
                table = [header] + container.data.map { datum in
                    var values = hasTimestamp
                        ? [container.comparisonDate(for: datum).map(TableValueFormatter.dateCopy) ?? ""]
                        : []
                    if hasFacet {
                        values.append(datum.facet ?? datum.facets?.joined(separator: ", ") ?? "")
                    }
                    return values + fields.map { field in
                        if let number = datum.numberFields[field] {
                            return TableValueFormatter.numberDisplay(number)
                        }
                        return datum.stringFields[field] ?? ""
                    }
                }
            } else {
                throw ExportError.notTabular
            }
            let output = format == .csv
                ? TableValueFormatter.csv(table)
                : TableValueFormatter.tsv(table)
            return Data(output.utf8)
        }
    }

    @MainActor static func saveAs(
        query: NrqlQuery, workbook: URL?, recurring: Bool = false
    ) async throws -> SaveResult? {
        let formats = formats(for: query)
        guard let preferred = formats.first else { throw ExportError.notTabular }
        guard let selection = chooseDestination(
            formats: formats, preferred: preferred, title: query.title,
            workbook: workbook, recurring: recurring, canDisableRecurring: true
        ) else { return nil }
        try await write(data: try data(for: query, format: selection.format), to: selection.url)
        let configuration = workbook.map {
            Configuration(format: selection.format, path: storedPath(selection.url, workbook: $0), update: true)
        }
        if selection.recurring, let workbook, let configuration {
            try grant(configuration, workbook: workbook, destination: selection.url)
        }
        return SaveResult(recurringConfiguration: selection.recurring ? configuration : nil)
    }

    @MainActor static func plans(for cells: [NrqlCell], workbook: URL?) -> [Plan] {
        let candidates = cells.compactMap { cell -> (NrqlCell, Configuration)? in
            guard let configuration = try? configuration(in: cell.configurationText),
                  configuration.update else { return nil }
            return (cell, configuration)
        }
        guard let workbook, !candidates.isEmpty else { return [] }

        var plans = candidates.compactMap { cell, configuration -> Plan? in
            authorizedDestination(configuration, workbook: workbook).map {
                Plan(cellID: cell.id, configuration: configuration, destination: $0)
            }
        }
        let missing = candidates.filter { cell, _ in
            !plans.contains(where: { $0.cellID == cell.id })
        }
        guard !missing.isEmpty else { return plans }

        let alert = NSAlert()
        alert.messageText = "Authorize recurring result exports?"
        alert.informativeText = "The workbook wants to update:\n\n"
            + missing.map { "• \($0.1.path)" }.joined(separator: "\n")
        alert.addButton(withTitle: "Approve")
        alert.addButton(withTitle: "Choose Locations…")
        alert.addButton(withTitle: "Skip")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            for (cell, configuration) in missing {
                let destination = configuration.destination(for: workbook)
                do {
                    try grant(configuration, workbook: workbook, destination: destination)
                    plans.append(.init(
                        cellID: cell.id, configuration: configuration, destination: destination
                    ))
                } catch {
                    cell.query.setResultExportStatus(path: configuration.path, writtenAt: nil, error: error.localizedDescription)
                }
            }
        case .alertSecondButtonReturn:
            for (cell, configuration) in missing {
                guard let selection = chooseDestination(
                    formats: formats(for: cell.query).isEmpty
                        ? [configuration.format]
                        : formats(for: cell.query),
                    preferred: configuration.format,
                    title: cell.query.title, workbook: workbook, recurring: true,
                    canDisableRecurring: false
                ) else { continue }
                let replacement = Configuration(
                    format: selection.format, path: storedPath(selection.url, workbook: workbook), update: true
                )
                do {
                    try grant(replacement, workbook: workbook, destination: selection.url)
                    plans.append(.init(
                        cellID: cell.id, configuration: replacement, destination: selection.url
                    ))
                } catch {
                    cell.query.setResultExportStatus(path: replacement.path, writtenAt: nil, error: error.localizedDescription)
                }
            }
        default:
            for (_, configuration) in missing {
                for cell in cells where
                    (try? Self.configuration(in: cell.configurationText)) == configuration {
                    cell.query.setResultExportStatus(
                        path: configuration.path, writtenAt: nil, error: "Recurring save was skipped; authorization is still required."
                    )
                }
            }
        }
        return plans
    }

    static func export(_ plan: Plan, query: NrqlQuery) async {
        do {
            let payload = try data(for: query, format: plan.configuration.format)
            try await writeAuthorized(data: payload, to: plan.destination)
            await query.setResultExportStatus(path: plan.configuration.path, writtenAt: Date(), error: nil)
        } catch {
            await query.setResultExportStatus(
                path: plan.configuration.path, writtenAt: nil, error: error.localizedDescription
            )
        }
    }

    static func reveal(configuration: Configuration, workbook: URL?) {
        guard let workbook else { return }
        NSWorkspace.shared.activateFileViewerSelecting([configuration.destination(for: workbook)])
    }

    static func storedPath(_ destination: URL, workbook: URL) -> String {
        let root = workbook.deletingLastPathComponent().standardizedFileURL.pathComponents
        let path = destination.standardizedFileURL.pathComponents
        guard path.starts(with: root), path.count > root.count else {
            return destination.standardizedFileURL.path
        }
        return path.dropFirst(root.count).joined(separator: "/")
    }

    @MainActor private static func chooseDestination(
        formats: [Format], preferred: Format, title: String, workbook: URL?,
        recurring: Bool, canDisableRecurring: Bool
    ) -> (url: URL, format: Format, recurring: Bool)? {
        guard !formats.isEmpty else { return nil }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = title + "." + preferred.rawValue
        panel.allowedContentTypes = formats.map(\.contentType)
        if let workbook { panel.directoryURL = workbook.deletingLastPathComponent() }
        let checkbox = NSButton(checkboxWithTitle: "Update this file after every successful run", target: nil, action: nil)
        checkbox.state = recurring ? .on : .off
        checkbox.isEnabled = canDisableRecurring && workbook != nil
        checkbox.lineBreakMode = .byTruncatingTail
        let accessory = NSView()
        accessory.translatesAutoresizingMaskIntoConstraints = false
        accessory.addSubview(checkbox)
        checkbox.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            accessory.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            checkbox.leadingAnchor.constraint(equalTo: accessory.leadingAnchor, constant: 20),
            checkbox.trailingAnchor.constraint(lessThanOrEqualTo: accessory.trailingAnchor, constant: -20),
            checkbox.centerYAnchor.constraint(equalTo: accessory.centerYAnchor),
        ])
        panel.accessoryView = accessory
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let format = Format(rawValue: url.pathExtension.lowercased()) ?? preferred
        return (url, format, workbook != nil && checkbox.state == .on)
    }

    private static func authorizedDestination(_ configuration: Configuration, workbook: URL) -> URL? {
        let destination = configuration.destination(for: workbook).standardizedFileURL
        guard let grant = grants.first(where: {
            $0.workbookPath == workbook.standardizedFileURL.path
                && $0.destinationPath == destination.path
        }) else { return nil }
        var stale = false
        guard let resolved = try? URL(
            resolvingBookmarkData: grant.bookmark, options: [.withSecurityScope],
            bookmarkDataIsStale: &stale
        ), !stale, resolved.standardizedFileURL == destination else { return nil }
        return resolved
    }

    private static func grant(_ configuration: Configuration, workbook: URL, destination: URL) throws {
        let bookmark = try destination.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil, relativeTo: nil
        )
        var records = grants.filter {
            !($0.workbookPath == workbook.standardizedFileURL.path
                && $0.destinationPath == destination.standardizedFileURL.path)
        }
        records.append(.init(
            workbookPath: workbook.standardizedFileURL.path,
            destinationPath: destination.standardizedFileURL.path,
            bookmark: bookmark
        ))
        UserDefaults.standard.set(try JSONEncoder().encode(records), forKey: grantsKey)
    }

    private static var grants: [Grant] {
        guard let data = UserDefaults.standard.data(forKey: grantsKey) else { return [] }
        return (try? JSONDecoder().decode([Grant].self, from: data)) ?? []
    }

    private static func writeAuthorized(data: Data, to url: URL) async throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        try await write(data: data, to: url)
    }

    static func write(data: Data, to url: URL) async throws {
        try await Task.detached {
            let temporary = url.deletingLastPathComponent()
                .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
            try data.write(to: temporary, options: .atomic)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: url)
            }
        }.value
    }
}
