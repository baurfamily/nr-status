import DuckDB
import Foundation
import LuaSwift

enum SQLRuntime {
    private static let runLock = NSLock()

    enum RuntimeError: LocalizedError {
        case fileAccessRequiresSavedWorkbook
        case pathOutsideWorkbook(String)
        case unsafeRawValue(String)
        case unsupportedStatement(String)
        case resultNotTabular(String)
        case timedOut
        case executionFailed(String)

        var errorDescription: String? {
            switch self {
            case .fileAccessRequiresSavedWorkbook:
                "File access requires a saved workbook."
            case .pathOutsideWorkbook(let path):
                "File access outside the workbook folder is not allowed: \(path)"
            case .unsafeRawValue(let name):
                "Raw variable '\(name)' contains characters that are unsafe in SQL."
            case .unsupportedStatement(let statement):
                "\(statement) is disabled in workbook SQL cells."
            case .resultNotTabular(let name):
                "Result '\(name)' is referenced as a table but is not tabular."
            case .timedOut:
                "The SQL query timed out."
            case .executionFailed(let statement):
                "DuckDB could not execute the statement: \(statement)"
            }
        }
    }

    private struct Parameterized {
        let sql: String
        let values: [JSONValue]
    }

    struct Mapping {
        let x: String?
        let facet: String?

        init(configuration: String) {
            let yaml = try? ConfigurationYAML(configuration)
            x = try? yaml?.scalarValue("x")
            facet = try? yaml?.scalarValue("facet")
        }
    }

    static func runAsync(
        _ source: String,
        results: [LuaRuntime.PriorResult],
        config: NrqlConnection,
        mapping: Mapping = .init(configuration: ""),
        workingDirectory: URL?,
        timeout: Int
    ) async throws -> LuaValue {
        final class Completion: @unchecked Sendable {
            private let lock = NSLock()
            private var completed = false
            func resumeOnce(_ body: () -> Void) {
                lock.lock()
                if completed { lock.unlock(); return }
                completed = true
                lock.unlock()
                body()
            }
        }
        let completion = Completion()
        let operation = Task.detached {
            try run(
                source, results: results, config: config, mapping: mapping,
                workingDirectory: workingDirectory, timeout: timeout
            )
        }
        return try await withCheckedThrowingContinuation { continuation in
            Task.detached {
                do {
                    let value = try await operation.value
                    completion.resumeOnce { continuation.resume(returning: value) }
                } catch {
                    completion.resumeOnce { continuation.resume(throwing: error) }
                }
            }
            Task.detached {
                try? await Task.sleep(for: .seconds(timeout))
                completion.resumeOnce {
                    operation.cancel()
                    continuation.resume(throwing: RuntimeError.timedOut)
                }
            }
        }
    }

    static func run(
        _ source: String,
        results: [LuaRuntime.PriorResult],
        config: NrqlConnection,
        mapping: Mapping = .init(configuration: ""),
        workingDirectory: URL?,
        timeout: Int
    ) throws -> LuaValue {
        runLock.lock()
        defer { runLock.unlock() }
        try Task.checkCancellation()
        let databaseConfiguration = Database.Configuration()
        try databaseConfiguration.setValue("false", forKey: "autoinstall_known_extensions")
        try databaseConfiguration.setValue("false", forKey: "autoload_known_extensions")
        let database = try Database(store: .inMemory, configuration: databaseConfiguration)
        let connection = try database.connect()

        let interpolated = try interpolate(source, config: config, results: results)
        let parameterized = try confineParameterPaths(interpolated, to: workingDirectory)
        let sql = try confineFileAccess(parameterized.sql, to: workingDirectory)
        try validateStatements(sql)
        let referenced = results.compactMap { result -> (String, LuaValue)? in
            guard let name = result.name, referencesIdentifier(name, in: source) else { return nil }
            return (name, result.value)
        }
        for (name, value) in referenced {
            try registerTable(name, value: value, connection: connection)
        }

        var lastRows: [LuaValue]?
        for item in try statements(in: sql, values: parameterized.values) {
            try Task.checkCancellation()
            do {
                if isRowReturning(item.sql) {
                    lastRows = try queryRows(item, connection: connection)
                } else if item.values.isEmpty {
                    _ = try connection.query(item.sql)
                } else {
                    let statement = try PreparedStatement(connection: connection, query: item.sql)
                    for (index, value) in item.values.enumerated() {
                        try bind(value, at: index + 1, to: statement)
                    }
                    _ = try statement.execute()
                }
            } catch {
                throw RuntimeError.executionFailed(error.localizedDescription)
            }
        }
        return lastRows.map { normalizedResult($0, mapping: mapping) } ??
            .table(["rows": .array([LuaValue.table(["statement": .string("completed")])])])
    }

    private static func queryRows(_ item: Parameterized, connection: Connection) throws -> [LuaValue] {
        let wrapped = "SELECT to_json(t) AS row FROM (\(trimmedStatement(item.sql))) t"
        let statement = try PreparedStatement(connection: connection, query: wrapped)
        for (index, value) in item.values.enumerated() {
            try bind(value, at: index + 1, to: statement)
        }
        let result = try statement.execute()
        let strings = result[0].cast(to: String.self)
        return strings.indices.compactMap { index in
            guard let encoded = strings[index],
                  let value = try? JSONDecoder().decode(JSONValue.self, from: Data(encoded.utf8))
            else { return nil }
            return value.luaValue
        }
    }

    private static func statements(in sql: String, values: [JSONValue]) throws -> [Parameterized] {
        var parts: [String] = []
        var start = 0
        var quote: Character?
        var lineComment = false
        var blockComment = false
        let characters = Array(sql)
        var index = 0
        while index < characters.count {
            let current = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if lineComment {
                if current == "\n" { lineComment = false }
            } else if blockComment {
                if current == "*", next == "/" { blockComment = false; index += 1 }
            } else if let delimiter = quote {
                if current == delimiter {
                    if next == delimiter { index += 1 } else { quote = nil }
                }
            } else if current == "'" || current == "\"" { quote = current }
            else if current == "-", next == "-" { lineComment = true; index += 1 }
            else if current == "/", next == "*" { blockComment = true; index += 1 }
            else if current == ";" {
                parts.append(String(characters[start..<index]))
                start = index + 1
            }
            index += 1
        }
        parts.append(String(characters[start...].prefix(characters.count - start)))

        let parameterPattern = try NSRegularExpression(pattern: #"\$(\d+)"#)
        return parts.compactMap { part -> Parameterized? in
            let source = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty else { return nil }
            let matches = parameterPattern.matches(
                in: source, range: NSRange(location: 0, length: (source as NSString).length)
            )
            var used: [Int] = []
            var replacements: [(NSRange, String)] = []
            for match in matches {
                let old = Int((source as NSString).substring(with: match.range(at: 1)))!
                if !used.contains(old) { used.append(old) }
                replacements.append((match.range, "$\(used.firstIndex(of: old)! + 1)"))
            }
            var statement = source
            for (range, replacement) in replacements.reversed() {
                statement = (statement as NSString).replacingCharacters(in: range, with: replacement)
            }
            return Parameterized(sql: statement, values: used.map { values[$0 - 1] })
        }
    }

    private static func interpolate(
        _ source: String,
        config: NrqlConnection,
        results: [LuaRuntime.PriorResult]
    ) throws -> Parameterized {
        let valuePattern = try NSRegularExpression(pattern: #"\{\{(.*?)\}\}"#, options: .dotMatchesLineSeparators)
        let rawPattern = try NSRegularExpression(pattern: #"\$\{(.*?)\}"#, options: .dotMatchesLineSeparators)
        let ns = source as NSString
        var values: [JSONValue] = []
        var sql = ""
        var cursor = 0
        for match in valuePattern.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            let context = lexicalContext(in: source, at: match.range.location)
            if context.quoted || context.commented {
                sql += ns.substring(
                    with: NSRange(location: cursor, length: NSMaxRange(match.range) - cursor)
                )
                cursor = NSMaxRange(match.range)
                continue
            }
            sql += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let expression = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = try NrqlInterpolation.evaluateValue(expression, results: results, config: config)
            if case .nil = value {
                throw NrqlInterpolation.InterpolationError.noValue(expression: expression)
            }
            values.append(try JSONValue(luaValue: value))
            sql += "$\(values.count)"
            cursor = NSMaxRange(match.range)
        }
        sql += ns.substring(from: cursor)

        let rawMatches = rawPattern.matches(in: sql, range: NSRange(location: 0, length: (sql as NSString).length))
        for match in rawMatches.reversed() {
            if lexicalContext(in: sql, at: match.range.location).commented { continue }
            let expression = (sql as NSString).substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let value = try NrqlInterpolation.evaluateValue(expression, results: results, config: config)
            let text: String
            switch value {
            case .string(let string): text = string
            case .number(let number):
                let isInteger = number.rounded() == number
                    && number >= Double(Int64.min) && number <= Double(Int64.max)
                text = isInteger ? String(Int64(number)) : String(number)
            case .bool(let bool): text = bool ? "true" : "false"
            default: throw NrqlInterpolation.InterpolationError.notText(expression: expression)
            }
            guard text.range(of: #"^[A-Za-z0-9_./ -]+$"#, options: .regularExpression) != nil else {
                throw RuntimeError.unsafeRawValue(expression)
            }
            sql = (sql as NSString).replacingCharacters(in: match.range, with: text)
        }
        return Parameterized(sql: sql, values: values)
    }

    private static func lexicalContext(
        in text: String, at offset: Int
    ) -> (quoted: Bool, commented: Bool) {
        let string = text as NSString
        var quote: unichar?
        var lineComment = false
        var blockComment = false
        var index = 0
        while index < offset {
            let current = string.character(at: index)
            let next = index + 1 < string.length ? string.character(at: index + 1) : nil
            if lineComment {
                if current == 10 { lineComment = false }
            } else if blockComment {
                if current == 42, next == 47 { blockComment = false; index += 1 }
            } else if let delimiter = quote {
                if current == delimiter {
                    if next == delimiter { index += 1 } else { quote = nil }
                }
            } else if current == 39 || current == 34 {
                quote = current
            } else if current == 45, next == 45 {
                lineComment = true
                index += 1
            } else if current == 47, next == 42 {
                blockComment = true
                index += 1
            }
            index += 1
        }
        return (quote != nil, lineComment || blockComment)
    }

    private static func bind(_ value: JSONValue, at index: Int, to statement: PreparedStatement) throws {
        switch value {
        case .string(let string): try statement.bind(string, at: index)
        case .number(let decimal):
            let number = NSDecimalNumber(decimal: decimal)
            if number.doubleValue.rounded() == number.doubleValue,
               decimal >= Decimal(Int64.min), decimal <= Decimal(Int64.max) {
                try statement.bind(number.int64Value, at: index)
            } else {
                try statement.bind(number.doubleValue, at: index)
            }
        case .bool(let bool): try statement.bind(bool, at: index)
        case .null: try statement.bind(nil as String?, at: index)
        case .array, .object:
            try statement.bind(try value.encodedText(), at: index)
        }
    }

    private static func registerTable(
        _ name: String, value: LuaValue, connection: Connection
    ) throws {
        let json = try JSONValue(luaValue: value)
        let rows: [JSONValue]
        if case .array(let valueRows) = json {
            rows = valueRows
        } else if case .array(let valueRows) = json["rows"] {
            rows = valueRows
        } else {
            throw RuntimeError.resultNotTabular(name)
        }
        guard rows.allSatisfy({ if case .object = $0 { true } else { false } }) else {
            throw RuntimeError.resultNotTabular(name)
        }
        let objects = rows.compactMap { row -> [String: JSONValue]? in
            if case .object(let fields) = row { return fields }
            return nil
        }
        let columns = Array(objects.flatMap(\.keys).reduce(into: Set<String>()) { $0.insert($1) }).sorted()
        guard !columns.isEmpty else { return }
        let definitions = columns.map { quoteIdentifier($0) + " " + sqlType(objects, column: $0) }
            .joined(separator: ", ")
        try connection.execute("CREATE TEMP TABLE \(quoteIdentifier(name)) (\(definitions))")
        guard !objects.isEmpty else { return }
        let insert = "INSERT INTO \(quoteIdentifier(name)) VALUES ("
            + columns.map { _ in "?" }.joined(separator: ", ") + ")"
        let statement = try PreparedStatement(connection: connection, query: insert)
        for object in objects {
            for (index, column) in columns.enumerated() {
                try bind(object[column] ?? .null, at: index + 1, to: statement)
            }
            _ = try statement.execute()
        }
    }

    private static func sqlType(_ objects: [[String: JSONValue]], column: String) -> String {
        let values = objects.compactMap { $0[column] }
        if values.allSatisfy({ if case .bool = $0 { true } else { if case .null = $0 { true } else { false } } }) {
            return "BOOLEAN"
        }
        if values.allSatisfy({
            if case .number(let n) = $0 {
                let value = NSDecimalNumber(decimal: n).doubleValue
                return value.rounded() == value
            }
            if case .null = $0 { return true }
            return false
        }) {
            return "BIGINT"
        }
        if values.allSatisfy({ if case .number = $0 { true } else { if case .null = $0 { true } else { false } } }) {
            return "DOUBLE"
        }
        return "VARCHAR"
    }

    private static func confineFileAccess(_ sql: String, to directory: URL?) throws -> String {
        let functionPattern = try! NSRegularExpression(
            pattern: #"\b(read_[a-z_]+|parquet_scan|csv_scan|glob)\s*\(\s*'((?:''|[^'])*)'"#,
            options: .caseInsensitive
        )
        let copyPattern = try! NSRegularExpression(
            pattern: #"\b(?:COPY|EXPORT)\b.*?\bTO\s*'((?:''|[^'])*)'"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        )
        var secured = sql
        for (pattern, capture) in [(copyPattern, 1), (functionPattern, 2)] {
            let matches = pattern.matches(in: secured, range: NSRange(location: 0, length: (secured as NSString).length))
            for match in matches.reversed() {
                let pathRange = match.range(at: capture)
                let path = (secured as NSString).substring(with: pathRange).replacingOccurrences(of: "''", with: "'")
                let absolute = try confinedURL(path, directory: directory)
                secured = (secured as NSString).replacingCharacters(
                    in: pathRange, with: absolute.path.replacingOccurrences(of: "'", with: "''")
                )
            }
        }
        let literalPattern = try! NSRegularExpression(pattern: #"'((?:''|[^'])*)'"#)
        for match in literalPattern.matches(
            in: secured, range: NSRange(location: 0, length: (secured as NSString).length)
        ).reversed() {
            let pathRange = match.range(at: 1)
            let path = (secured as NSString).substring(with: pathRange).replacingOccurrences(of: "''", with: "'")
            guard path.contains("/") || path.contains("\\") || path.contains("*") || path.contains("?")
                || path.range(
                    of: #"\.(csv|tsv|jsonl?|ndjson|parquet|db|sqlite|txt|gz|zst|avro|orc)$"#,
                    options: [.regularExpression, .caseInsensitive]
                ) != nil else { continue }
            let absolute = try confinedURL(path, directory: directory)
            secured = (secured as NSString).replacingCharacters(
                in: pathRange, with: absolute.path.replacingOccurrences(of: "'", with: "''")
            )
        }
        return secured
    }

    private static func confineParameterPaths(
        _ parameterized: Parameterized, to directory: URL?
    ) throws -> Parameterized {
        let functionPattern = try! NSRegularExpression(
            pattern: #"\b(?:read_[a-z_]+|parquet_scan|csv_scan|glob)\s*\(\s*\$(\d+)"#,
            options: .caseInsensitive
        )
        let copyPattern = try! NSRegularExpression(
            pattern: #"\b(?:COPY|EXPORT)\b.*?\bTO\s*\$(\d+)"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        )
        var values = parameterized.values
        let range = NSRange(location: 0, length: (parameterized.sql as NSString).length)
        for pattern in [functionPattern, copyPattern] {
            for match in pattern.matches(in: parameterized.sql, range: range) {
                let index = Int((parameterized.sql as NSString).substring(with: match.range(at: 1)))! - 1
                guard values.indices.contains(index), case .string(let path) = values[index] else { continue }
                values[index] = .string(try confinedURL(path, directory: directory).path)
            }
        }
        return Parameterized(sql: parameterized.sql, values: values)
    }

    private static func confinedURL(_ path: String, directory: URL?) throws -> URL {
        guard let directory else { throw RuntimeError.fileAccessRequiresSavedWorkbook }
        if URL(string: path)?.scheme != nil {
            throw RuntimeError.pathOutsideWorkbook(path)
        }
        let candidate = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : directory.appendingPathComponent(path))
            .resolvingSymlinksInPath().standardizedFileURL
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        guard candidate.path == root.path || candidate.path.hasPrefix(root.path + "/") else {
            throw RuntimeError.pathOutsideWorkbook(path)
        }
        return candidate
    }

    private static func validateStatements(_ sql: String) throws {
        if sql.range(of: #"\b(?:ATTACH|INSTALL|LOAD|CREATE\s+SECRET)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            throw RuntimeError.unsupportedStatement("External databases, extensions, and secrets")
        }
        if sql.range(of: #"(?i)\b(?:https?|s3|gcs|azure)://"#, options: .regularExpression) != nil {
            throw RuntimeError.unsupportedStatement("Network file access")
        }
    }

    private static func normalizedResult(_ rows: [LuaValue], mapping: Mapping) -> LuaValue {
        let objects = rows.compactMap(\.tableValue)
        let stringColumns = objects.flatMap(\.keys).reduce(into: Set<String>()) { columns, key in
            let values = objects.compactMap { $0[key] }
            if values.allSatisfy({ $0.stringValue != nil || $0 == .nil }) { columns.insert(key) }
        }.sorted()
        let temporalColumn = mapping.x ?? stringColumns.first { column in
            objects.compactMap { $0[column]?.stringValue }.compactMap(dateValue).count > 0
        }
        let facetColumns = mapping.facet.map { [$0] }
            ?? stringColumns.filter { $0 != temporalColumn && $0 != "facet" }
        let normalized = rows.map { value -> LuaValue in
            guard var object = value.tableValue else { return value }
            var timestamp: Double?
            if let temporalColumn, let string = object[temporalColumn]?.stringValue {
                timestamp = dateValue(string)?.timeIntervalSince1970
            }
            if let timestamp {
                object[temporalColumn!] = .nil
                object["timestamp"] = .number(timestamp)
            }
            let facets = facetColumns.compactMap { object[$0]?.stringValue.map(LuaValue.string) }
            if facets.count == 1 {
                object["facet"] = facets[0]
            } else if facets.count > 1 {
                object["facet"] = .array(facets)
            }
            return .table(object)
        }
        return .table([
            "rows": .array(normalized),
            "facets": .array(facetColumns.map(LuaValue.string)),
        ])
    }

    private static func dateValue(_ string: String) -> Foundation.Date? {
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let value = timestamp.date(from: string) { return value }
        timestamp.formatOptions = [.withInternetDateTime]
        if let value = timestamp.date(from: string) { return value }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["yyyy-MM-dd HH:mm:ss.SSSSSS", "yyyy-MM-dd HH:mm:ss.SSS", "yyyy-MM-dd HH:mm:ss"] {
            day.dateFormat = format
            if let value = day.date(from: string) { return value }
        }
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: string)
    }

    private static func isRowReturning(_ sql: String) -> Bool {
        let start = trimmedStatement(sql).uppercased()
        return start.hasPrefix("SELECT") || start.hasPrefix("WITH") || start.hasPrefix("VALUES")
            || start.hasPrefix("TABLE") || start.hasPrefix("PRAGMA") || start.hasPrefix("EXPLAIN")
            || start.hasPrefix("SHOW") || start.hasPrefix("DESCRIBE")
    }

    private static func trimmedStatement(_ sql: String) -> String {
        sql.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ";"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func referencesIdentifier(_ identifier: String, in sql: String) -> Bool {
        SQLSyntax.references(identifier, in: sql)
    }

    private static func quoteIdentifier(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func sqlString(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }
}
