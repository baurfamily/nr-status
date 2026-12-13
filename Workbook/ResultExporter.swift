import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum ResultExporter {
    enum Format: String, Codable, CaseIterable {
        case png, pdf, csv, tsv, json, txt

        var title: String {
            switch self {
            case .png: "PNG image"
            case .pdf: "PDF document"
            case .csv: "CSV"
            case .tsv: "TSV"
            case .json: "JSON"
            case .txt: "Plain text"
            }
        }

        var contentType: UTType {
            switch self {
            case .png: .png
            case .pdf: .pdf
            case .csv: .commaSeparatedText
            case .tsv: .tabSeparatedText
            case .json: .json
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

    enum AuthorizationPolicy {
        case interactive
        case authorizedOnly
        case disabled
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
        var formats: [Format] = []
        if isDisplayingChart(query) {
            formats += [.png, .pdf]
        }
        if query.kind == .lua, query.displayedConsole != nil {
            formats.append(.txt)
        }
        if query.resultContainer != nil {
            formats += [.csv, .tsv]
        }
        if query.jsonResult != nil || query.resultContainer != nil {
            formats.append(.json)
        }
        return formats
    }

    @MainActor static func data(for query: NrqlQuery, format: Format) throws -> Data {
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
        case .json:
            let value: JSONValue
            if let jsonResult = query.jsonResult {
                value = jsonResult
            } else if let container = query.resultContainer {
                value = try JSONValue(luaValue: LuaResultBridge.luaValue(from: container))
            } else {
                throw ExportError.unsupportedFormat
            }
            return Data(try value.encodedText(pretty: true).utf8)
        case .png:
#if !WORKBOOK_WIDGET
            guard let png = chartPNG(for: query) else { throw ExportError.unsupportedFormat }
            return png
#else
            throw ExportError.unsupportedFormat
#endif
        case .pdf:
#if !WORKBOOK_WIDGET
            guard let pdf = chartPDF(for: query) else { throw ExportError.unsupportedFormat }
            return pdf
#else
            throw ExportError.unsupportedFormat
#endif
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

    @MainActor static func plans(
        for cells: [NrqlCell], workbook: URL?, policy: AuthorizationPolicy = .interactive
    ) -> [Plan] {
        guard policy != .disabled else { return [] }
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

        if policy == .authorizedOnly {
            for (cell, configuration) in missing {
                cell.query.setResultExportStatus(
                    path: configuration.path, writtenAt: nil,
                    error: ExportError.authorizationRequired.localizedDescription
                )
            }
            return plans
        }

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

    @MainActor static func export(_ plan: Plan, query: NrqlQuery) async {
        do {
            let payload = try data(for: query, format: plan.configuration.format)
            try await writeAuthorized(data: payload, to: plan.destination)
            query.setResultExportStatus(path: plan.configuration.path, writtenAt: Date(), error: nil)
        } catch {
            query.setResultExportStatus(
                path: plan.configuration.path, writtenAt: nil, error: error.localizedDescription
            )
        }
    }

    private static func isDisplayingChart(_ query: NrqlQuery) -> Bool {
#if !WORKBOOK_WIDGET
            guard query.format?.hidesChart != true,
                  query.format?.showsJSON != true,
                  query.format?.showsConsole != true,
                  query.jsonResult == nil,
                  query.resultContainer != nil else { return false }
            let type = query.format?.type
                ?? ChartAvailability(result: query, kind: query.kind).availableTypes.first
            return type != nil && type != .table
#else
            false
#endif
    }

#if !WORKBOOK_WIDGET
    @MainActor private static func chartView(for query: NrqlQuery, width: CGFloat) -> some View {
            Group {
                if let container = query.resultContainer {
                    ConfigurableChartView(
                        resultsContainer: container, format: query.format,
                        configurationShowing: .constant(false)
                    )
                    .withoutConfiguration()
                    .documentSized()
                }
            }
            .frame(width: width)
            .background(Color.white)
            .environment(\.colorScheme, .light)
    }

    @MainActor private static func chartPNG(for query: NrqlQuery) -> Data? {
            let renderer = ImageRenderer(content: chartView(for: query, width: 700))
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff)
            else { return nil }
            return bitmap.representation(using: .png, properties: [:])
    }

    @MainActor private static func chartPDF(for query: NrqlQuery) -> Data? {
            let page = CGSize(width: 612, height: 792)
            let margin: CGFloat = 36
            let renderer = ImageRenderer(content: chartView(for: query, width: page.width - margin * 2))
            var renderedSize = CGSize.zero
            renderer.render { size, _ in renderedSize = size }
            guard renderedSize.width > 0, renderedSize.height > 0 else { return nil }
            let output = NSMutableData()
            var box = CGRect(origin: .zero, size: page)
            guard let consumer = CGDataConsumer(data: output as CFMutableData),
                  let context = CGContext(consumer: consumer, mediaBox: &box, nil)
            else { return nil }
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(box)
            let scale = min(
                (page.width - margin * 2) / renderedSize.width,
                (page.height - margin * 2) / renderedSize.height
            )
            context.translateBy(
                x: page.width / 2 - renderedSize.width * scale / 2,
                y: page.height / 2 - renderedSize.height * scale / 2
            )
            context.scaleBy(x: scale, y: scale)
            renderer.render { _, draw in draw(context) }
            context.endPDFPage()
            context.closePDF()
            return output as Data
    }
#endif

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
        let accessory = SaveAccessoryView(
            panel: panel, formats: formats, selected: preferred,
            recurring: recurring, canDisableRecurring: canDisableRecurring && workbook != nil
        )
        panel.accessoryView = accessory
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let format = accessory.selectedFormat
        return (url, format, workbook != nil && accessory.recurring)
    }

    static func authorizedDestination(
        _ configuration: Configuration, workbook: URL,
        migratingDefaults: Bool = true
    ) -> URL? {
        let destination = configuration.destination(for: workbook).standardizedFileURL
        guard let grant = grants(migratingDefaults: migratingDefaults).first(where: {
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

    @MainActor private final class SaveAccessoryView: NSView {
        private let panel: NSSavePanel
        private let popup = NSPopUpButton()
        private let checkbox = NSButton(
            checkboxWithTitle: "Update this file after every successful run",
            target: nil, action: nil
        )
        private let formats: [ResultExporter.Format]

        var selectedFormat: ResultExporter.Format { formats[popup.indexOfSelectedItem] }
        var recurring: Bool { checkbox.state == .on }

        init(
            panel: NSSavePanel, formats: [ResultExporter.Format],
            selected: ResultExporter.Format, recurring: Bool, canDisableRecurring: Bool
        ) {
            self.panel = panel
            self.formats = formats
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false

            let label = NSTextField(labelWithString: "Format:")
            label.translatesAutoresizingMaskIntoConstraints = false
            popup.translatesAutoresizingMaskIntoConstraints = false
            checkbox.translatesAutoresizingMaskIntoConstraints = false
            for format in formats { popup.addItem(withTitle: format.title) }
            popup.selectItem(at: formats.firstIndex(of: selected) ?? 0)
            popup.target = self
            popup.action = #selector(formatChanged)
            checkbox.state = recurring ? .on : .off
            checkbox.isEnabled = canDisableRecurring

            let controls = NSStackView(views: [label, popup])
            controls.orientation = .horizontal
            controls.spacing = 8
            controls.alignment = .centerY
            controls.translatesAutoresizingMaskIntoConstraints = false
            addSubview(controls)
            addSubview(checkbox)
            NSLayoutConstraint.activate([
                heightAnchor.constraint(greaterThanOrEqualToConstant: 66),
                widthAnchor.constraint(greaterThanOrEqualToConstant: 420),
                controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
                controls.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
                checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
                checkbox.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
                controls.topAnchor.constraint(equalTo: topAnchor, constant: 8),
                checkbox.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 8),
                checkbox.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            ])
            updatePanelFormat()
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        @objc private func formatChanged() {
            updatePanelFormat()
        }

        private func updatePanelFormat() {
            let format = selectedFormat
            panel.allowedContentTypes = [format.contentType]
            let name = panel.nameFieldStringValue
            let base = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
            panel.nameFieldStringValue = base + "." + format.rawValue
        }
    }

    private static func grant(_ configuration: Configuration, workbook: URL, destination: URL) throws {
        let bookmark = try destination.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil, relativeTo: nil
        )
        var records = grants().filter {
            !($0.workbookPath == workbook.standardizedFileURL.path
                && $0.destinationPath == destination.standardizedFileURL.path)
        }
        records.append(.init(
            workbookPath: workbook.standardizedFileURL.path,
            destinationPath: destination.standardizedFileURL.path,
            bookmark: bookmark
        ))
        sharedDefaults.set(try JSONEncoder().encode(records), forKey: grantsKey)
    }

    private static func grants(migratingDefaults: Bool = true) -> [Grant] {
        if migratingDefaults { migrateGrantDefaults() }
        let data = sharedDefaults.data(forKey: grantsKey)
            ?? UserDefaults.standard.data(forKey: grantsKey)
        guard let data else { return [] }
        return (try? JSONDecoder().decode([Grant].self, from: data)) ?? []
    }

    private static var sharedDefaults: UserDefaults { NerdgraphConfig.sharedDefaults }

    private static func migrateGrantDefaults() {
        guard sharedDefaults.object(forKey: grantsKey) == nil,
              let value = UserDefaults.standard.object(forKey: grantsKey) else { return }
        sharedDefaults.set(value, forKey: grantsKey)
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
