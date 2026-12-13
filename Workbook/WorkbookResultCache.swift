import CryptoKit
import Foundation

enum WorkbookResultCache {
    static let schemaVersion = 1

    enum Settings {
        static let enabledKey = "workbookResultCacheEnabled"
        static let dedicatedLocationKey = "workbookResultCacheDedicated"
        static let directoryKey = "workbookResultCacheDirectory"
        static let registryKey = "workbookResultCacheDirectories"
        static let defaults = NerdgraphConfig.sharedDefaults

        fileprivate static func migrate(_ key: String) {
            guard defaults.object(forKey: key) == nil,
                  let value = UserDefaults.standard.object(forKey: key) else { return }
            defaults.set(value, forKey: key)
        }

        static func migrateDefaults() {
            [enabledKey, dedicatedLocationKey, directoryKey, registryKey].forEach(migrate)
        }

        static var isEnabled: Bool {
            isEnabled(migratingDefaults: true)
        }

        static func isEnabled(migratingDefaults: Bool) -> Bool {
            if migratingDefaults { migrate(enabledKey) }
            let source = defaults.object(forKey: enabledKey) == nil
                ? UserDefaults.standard : defaults
            return source.bool(forKey: enabledKey)
        }

        static var dedicatedDirectory: URL? {
            dedicatedDirectory(migratingDefaults: true)
        }

        static func dedicatedDirectory(migratingDefaults: Bool) -> URL? {
            if migratingDefaults {
                migrate(dedicatedLocationKey)
                migrate(directoryKey)
            }
            let locationSource = defaults.object(forKey: dedicatedLocationKey) == nil
                ? UserDefaults.standard : defaults
            let directorySource = defaults.object(forKey: directoryKey) == nil
                ? UserDefaults.standard : defaults
            guard locationSource.bool(forKey: dedicatedLocationKey),
                  let path = directorySource.string(forKey: directoryKey),
                  !path.isEmpty else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    struct Manifest: Codable, Sendable {
        var schemaVersion: Int
        var workbookName: String
        var workbookPath: String
        var updatedAt: Date
        var entries: [ManifestEntry]
    }

    struct ManifestEntry: Codable, Sendable {
        var ordinal: Int
        var sourceHash: String
        var kind: String
        var fileName: String
        var updatedAt: Date
        var checksum: String
    }

    struct Entry: Codable, Sendable {
        var schemaVersion: Int
        var ordinal: Int
        var sourceHash: String
        var kind: String
        var state: State
        var executedAt: Date
        var appVersion: String
        var connection: NrqlConnection.Snapshot?
        var documentConfig: NrqlConnection?
        var sqlFilePaths: [String]?
        var sqlSourceFiles: [SourceFile]?
        var errorAt: Date? = nil
        var error: String? = nil
    }

    enum State: Codable, Sendable {
        case tabular(JSONValue)
        case sqlColumnar(JSONValue)
        case json(JSONValue, [CachedBinding])
        case console([String])
        case failed(String)
    }

    struct CachedBinding: Codable, Sendable {
        var name: String
        var expression: String?
        var value: JSONValue
        var literalValue: String?
    }

    struct SourceFile: Codable, Sendable {
        var path: String
        var modificationDate: Date?
        var size: Int64?

        var isCurrent: Bool {
            guard let values = try? URL(fileURLWithPath: path).resourceValues(
                forKeys: [.contentModificationDateKey, .fileSizeKey]
            ) else { return false }
            return values.contentModificationDate == modificationDate
                && Int64(values.fileSize ?? 0) == size
        }
    }

    struct CellIdentity: Sendable {
        var ordinal: Int
        var sourceHash: String
    }

    enum Diagnostic: Sendable {
        case disabled
        case missing
        case readable(Entry)
        case unreadable
    }

    static func cacheDirectory(
        for workbook: URL, migratingDefaults: Bool = true
    ) -> URL? {
        let name = workbook.deletingPathExtension().lastPathComponent
        if migratingDefaults {
            Settings.migrate(Settings.dedicatedLocationKey)
            Settings.migrate(Settings.directoryKey)
        }
        let locationSource = Settings.defaults.object(
            forKey: Settings.dedicatedLocationKey
        ) == nil ? UserDefaults.standard : Settings.defaults
        if locationSource.bool(forKey: Settings.dedicatedLocationKey) {
            guard let root = Settings.dedicatedDirectory(
                migratingDefaults: false
            ) else { return nil }
            let pathHash = digest(
                workbook.resolvingSymlinksInPath().standardizedFileURL.path
            ).prefix(10)
            return root.appendingPathComponent(
                "\(name).\(pathHash).cache", isDirectory: true
            )
        }
        return workbook.deletingLastPathComponent()
            .appendingPathComponent(".\(name).cache", isDirectory: true)
    }

    static func sourceHash(_ cell: NrqlCell) -> String {
        let source = NrqlCellSource(stored: cell.text)
        let canonical = [
            cell.kind.rawValue,
            (source.configuration ?? "").trimmingCharacters(in: .newlines),
            cell.kind.unwrap(cell.text).trimmingCharacters(in: .newlines),
        ].joined(separator: "\n\u{0}\n")
        return digest(canonical)
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func snapshot(for cell: NrqlCell, ordinal: Int) -> Entry? {
        guard let state: State = {
            switch cell.query.state {
            case .loaded(let container):
                guard let rows = try? JSONValue(luaValue: LuaResultBridge.rowsValue(from: container)) else {
                    return nil
                }
                return .tabular(.object([
                    "nrql": .string(container.nrql),
                    "results": rows,
                    "metadata": .object([
                        "timeWindow": .null,
                        "facets": container.metadata.facets.map { .array($0.map(JSONValue.string)) } ?? .null,
                    ]),
                ]))
            case .sqlLoaded(let result):
                return .sqlColumnar(result.jsonValue)
            case .jsonLoaded(let value):
                return .json(value, cell.query.inspectedBindings.compactMap { binding in
                    guard let value = binding.value else { return nil }
                    return CachedBinding(
                        name: binding.name, expression: binding.expression,
                        value: value, literalValue: binding.literalValue
                    )
                })
            case .consoleLoaded:
                return .console(cell.query.displayedConsole ?? [])
            case .failed(let message):
                return .failed(message)
            default:
                return nil
            }
        }() else { return nil }
        let executedAt: Date
        if case .failed = state {
            executedAt = Date()
        } else {
            guard let loadedAt = cell.query.loadedAt else { return nil }
            executedAt = loadedAt
        }

        return Entry(
            schemaVersion: schemaVersion,
            ordinal: ordinal,
            sourceHash: sourceHash(cell),
            kind: cell.kind.rawValue,
            state: state,
            executedAt: executedAt,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            connection: cell.query.loadedConnection,
            documentConfig: cell.query.loadedDocumentConfig,
            sqlFilePaths: cell.kind == .sql ? sqlFileReferences(in: cell.query.nrql) : nil,
            sqlSourceFiles: nil
        )
    }

    static func store(_ entry: Entry, workbook: URL) throws {
        guard Settings.isEnabled, let directory = cacheDirectory(for: workbook) else { return }
        var entry = entry
        entry.sqlSourceFiles = entry.sqlFilePaths?.compactMap {
            sourceFile(for: $0, relativeTo: workbook.deletingLastPathComponent())
        }
        if case .failed(let message) = entry.state {
            entry.errorAt = entry.executedAt
            let manifestURL = directory.appendingPathComponent("manifest.json")
            if let manifest = try? readManifest(at: manifestURL),
               let existingItem = manifest.entries.first(where: {
                   $0.ordinal == entry.ordinal && $0.sourceHash == entry.sourceHash
               }),
               let data = try? Data(contentsOf: directory.appendingPathComponent(existingItem.fileName)) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                if let preserved = try? decoder.decode(Entry.self, from: data),
                   !isFailed(preserved.state) {
                    var preserved = preserved
                    preserved.error = message
                    preserved.errorAt = entry.executedAt
                    entry = preserved
                } else {
                    entry.error = message
                }
            } else {
                entry.error = message
            }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: directory.path
        )
        let fileName = String(format: "%04d-%@.cache", entry.ordinal, String(entry.sourceHash.prefix(16)))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let cacheFile = directory.appendingPathComponent(fileName)
        let cacheData = try encoder.encode(entry)
        try cacheData.write(to: cacheFile, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: cacheFile.path
        )

        let manifestURL = directory.appendingPathComponent("manifest.json")
        var manifest = (try? readManifest(at: manifestURL)) ?? Manifest(
            schemaVersion: schemaVersion,
            workbookName: workbook.lastPathComponent,
            workbookPath: workbook.resolvingSymlinksInPath().path,
            updatedAt: Date(),
            entries: []
        )
        manifest.updatedAt = Date()
        manifest.entries.removeAll {
            $0.ordinal == entry.ordinal || $0.sourceHash == entry.sourceHash
        }
        manifest.entries.append(.init(
            ordinal: entry.ordinal, sourceHash: entry.sourceHash, kind: entry.kind,
            fileName: fileName, updatedAt: entry.executedAt, checksum: digest(cacheData)
        ))
        try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: manifestURL.path
        )
        register(directory)
        removeOrphans(in: directory, manifest: manifest)
    }

    static func entries(for identities: [CellIdentity], workbook: URL) -> [Int: Entry] {
        guard Settings.isEnabled, let directory = cacheDirectory(for: workbook),
              let manifest = try? readManifest(at: directory.appendingPathComponent("manifest.json")),
              manifest.schemaVersion == schemaVersion,
              manifest.workbookPath == workbook.resolvingSymlinksInPath().path
        else { return [:] }

        let validOrdinals = Set(identities.map(\.ordinal))
        let matches = manifest.entries.filter { item in
            validOrdinals.contains(item.ordinal) && identities.contains(where: {
                $0.ordinal == item.ordinal && $0.sourceHash == item.sourceHash
            })
        }
        if matches.count != manifest.entries.count {
            var cleaned = manifest
            cleaned.entries = matches
            cleaned.updatedAt = Date()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try? encoder.encode(cleaned).write(
                to: directory.appendingPathComponent("manifest.json"), options: .atomic
            )
            removeOrphans(in: directory, manifest: cleaned)
        }

        var found: [Int: Entry] = [:]
        var invalidFiles = Set<String>()
        for item in matches {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let url = directory.appendingPathComponent(item.fileName)
            guard let data = try? Data(contentsOf: url),
                  digest(data) == item.checksum,
                  let entry = try? decoder.decode(Entry.self, from: data),
                  entry.schemaVersion == schemaVersion,
                  entry.sourceHash == item.sourceHash,
                  entry.ordinal == item.ordinal
            else {
                invalidFiles.insert(item.fileName)
                continue
            }
            found[item.ordinal] = entry
        }
        if !invalidFiles.isEmpty {
            var cleaned = manifest
            cleaned.entries.removeAll { invalidFiles.contains($0.fileName) }
            cleaned.updatedAt = Date()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try? encoder.encode(cleaned).write(
                to: directory.appendingPathComponent("manifest.json"), options: .atomic
            )
            for name in invalidFiles {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
        return found
    }

    static func diagnostic(
        for identity: CellIdentity, workbook: URL,
        migratingDefaults: Bool = true
    ) -> Diagnostic {
        guard Settings.isEnabled(migratingDefaults: migratingDefaults) else {
            return .disabled
        }
        guard let directory = cacheDirectory(
            for: workbook, migratingDefaults: migratingDefaults
        ) else { return .missing }
        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return .missing }
        guard let manifest = try? readManifest(at: manifestURL),
              manifest.schemaVersion == schemaVersion,
              manifest.workbookPath == workbook.resolvingSymlinksInPath().path
        else { return .unreadable }
        guard let item = manifest.entries.first(where: {
            $0.ordinal == identity.ordinal && $0.sourceHash == identity.sourceHash
        }) else { return .missing }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = directory.appendingPathComponent(item.fileName)
        guard let data = try? Data(contentsOf: file),
              digest(data) == item.checksum,
              let entry = try? decoder.decode(Entry.self, from: data),
              entry.schemaVersion == schemaVersion,
              entry.sourceHash == identity.sourceHash,
              entry.ordinal == identity.ordinal
        else { return .unreadable }
        return .readable(entry)
    }

    @MainActor static func restore(_ entry: Entry, into query: NrqlQuery) throws {
        let cacheIsStale = entry.sqlSourceFiles?.contains(where: { !$0.isCurrent }) == true
            || query.readsDocumentConfig && entry.documentConfig == nil
        switch entry.state {
        case .tabular(let value):
            let container = try JSONDecoder().decode(
                NrdbResultContainer.self, from: Data(try value.encodedText().utf8)
            )
            query.setState(
                .loaded(container), connection: entry.connection,
                documentConfig: entry.documentConfig,
                cachedAt: entry.executedAt, cacheIsStale: cacheIsStale,
                executionError: entry.error, executionErrorAt: entry.errorAt
            )
        case .sqlColumnar(let value):
            query.setState(
                .sqlLoaded(SQLResult(value: value)),
                connection: entry.connection, documentConfig: entry.documentConfig,
                cachedAt: entry.executedAt,
                cacheIsStale: cacheIsStale,
                executionError: entry.error, executionErrorAt: entry.errorAt
            )
        case .json(let value, let cachedBindings):
            let bindings = cachedBindings.map {
                LuaRuntime.PriorResult(name: $0.name, value: $0.value.luaValue)
            }
            let inspected = cachedBindings.map {
                BindingResult(
                    name: $0.name, expression: $0.expression,
                    value: $0.value, literalValue: $0.literalValue
                )
            }
            query.setState(
                .jsonLoaded(value), connection: entry.connection,
                documentConfig: entry.documentConfig,
                bindings: bindings, bindingResults: inspected, cachedAt: entry.executedAt,
                cacheIsStale: cacheIsStale,
                executionError: entry.error, executionErrorAt: entry.errorAt
            )
        case .console(let output):
            query.setState(
                .consoleLoaded, connection: entry.connection,
                documentConfig: entry.documentConfig,
                printedOutput: output, cachedAt: entry.executedAt,
                cacheIsStale: cacheIsStale,
                executionError: entry.error, executionErrorAt: entry.errorAt
            )
        case .failed(let message):
            query.setState(
                .failed(message),
                executionErrorAt: entry.errorAt ?? entry.executedAt
            )
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isFailed(_ state: State) -> Bool {
        if case .failed = state { return true }
        return false
    }

    private static func sqlFileReferences(in sql: String) -> [String] {
        let pattern = try! NSRegularExpression(
            pattern: #"\b(?:read_[a-z_]+|parquet_scan|csv_scan|glob|FROM|JOIN)\s*(?:\(\s*)?'((?:''|[^'])*)'"#,
            options: .caseInsensitive
        )
        let matches = pattern.matches(in: sql, range: NSRange(sql.startIndex..., in: sql))
        return Array(Set(matches.compactMap {
            guard let range = Range($0.range(at: 1), in: sql) else { return nil }
            let path = String(sql[range]).replacingOccurrences(of: "''", with: "'")
            guard path.contains("/") || path.contains(".") else { return nil }
            return path
        })).sorted()
    }

    private static func sourceFile(for path: String, relativeTo directory: URL) -> SourceFile? {
        guard !path.contains("*"), !path.contains("?") else { return nil }
        let url = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : directory.appendingPathComponent(path))
            .resolvingSymlinksInPath().standardizedFileURL
        guard url.path == directory.resolvingSymlinksInPath().path
                || url.path.hasPrefix(directory.resolvingSymlinksInPath().path + "/"),
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        else { return nil }
        return SourceFile(
            path: url.path,
            modificationDate: values.contentModificationDate,
            size: Int64(values.fileSize ?? 0)
        )
    }

    static func clear(for workbook: URL) throws {
        guard let directory = cacheDirectory(for: workbook) else { return }
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
        Settings.migrate(Settings.registryKey)
        var paths = Set(Settings.defaults.stringArray(forKey: Settings.registryKey) ?? [])
        paths.remove(directory.path)
        Settings.defaults.set(paths.sorted(), forKey: Settings.registryKey)
    }

    static func clearAll() throws {
        Settings.migrate(Settings.registryKey)
        let paths = Settings.defaults.stringArray(forKey: Settings.registryKey) ?? []
        for path in paths {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: path, isDirectory: true))
        }
        Settings.defaults.removeObject(forKey: Settings.registryKey)
    }

    static var registeredDirectories: [URL] {
        Settings.migrate(Settings.registryKey)
        return (Settings.defaults.stringArray(forKey: Settings.registryKey) ?? [])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func totalSize() -> Int64 {
        registeredDirectories.reduce(into: 0) { total, directory in
            guard let enumerator = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: [.fileSizeKey]
            ) else { return }
            for case let file as URL in enumerator {
                total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
    }

    private static func readManifest(at url: URL) throws -> Manifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Manifest.self, from: Data(contentsOf: url))
    }

    private static func register(_ directory: URL) {
        Settings.migrate(Settings.registryKey)
        var paths = Set(Settings.defaults.stringArray(forKey: Settings.registryKey) ?? [])
        paths.insert(directory.path)
        Settings.defaults.set(paths.sorted(), forKey: Settings.registryKey)
    }

    private static func removeOrphans(in directory: URL, manifest: Manifest) {
        let current = Set(manifest.entries.map(\.fileName) + ["manifest.json"])
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }
        for file in files where !current.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
