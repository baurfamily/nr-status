import Foundation

final class SQLResult: @unchecked Sendable {
    let columnNames: [String]
    let columns: [[JSONValue?]]
    let rowCount: Int
    let facets: [String]
    private var displayCache: [Int: [String]] = [:]
    private var copiedDisplayCache: [Int: [String]] = [:]

    init(value: JSONValue) {
        let values: [JSONValue]
        if case .array(let rows) = value["rows"] { values = rows } else { values = [] }
        let names: [String] = {
            if case .array(let columns) = value["columns"] {
                return columns.compactMap {
                    if case .string(let name) = $0 { return name }
                    return nil
                }
            }
            guard case .object(let first) = values.first else { return [] }
            return first.keys.sorted()
        }()
        columnNames = names
        rowCount = values.count
        columns = names.map { name in
            values.map { value in
                guard case .object(let fields) = value else { return nil }
                return fields[name]
                    ?? fields[name.lowercased()]
                    ?? (Self.isTimeColumn(name) ? fields["timestamp"] : nil)
            }
        }
        if case .array(let values) = value["facets"] {
            facets = values.compactMap {
                if case .string(let text) = $0 { return text }
                return nil
            }
        } else {
            facets = []
        }
    }

    var shouldDefaultToTable: Bool {
        columnNames.count > 8 || rowCount > 1_000 || columns.allSatisfy { column in
            column.first.map {
                if case .number = $0 { return false }
                return true
            } ?? true
        }
    }

    var numericColumnNames: [String] {
        columnNames.enumerated().compactMap { item in
            guard columns[item.offset].contains(where: {
                if case .number = $0 { return true }
                return false
            }) else { return nil }
            return item.element
        }
    }

    var hasTimeColumn: Bool {
        columnNames.contains(where: Self.isTimeColumn)
    }

    var chartShape: ChartShape {
        ChartShape(
            prefersTable: columnNames.count > 8 || rowCount > 1_000,
            isEvents: hasTimeColumn,
            isFaceted: !facets.isEmpty,
            fieldCount: columnNames.count,
            numberFieldCount: numericColumnNames.count,
            rowCount: rowCount,
            isSQL: true
        )
    }

    func value(row: Int, column: Int) -> JSONValue? {
        guard columns.indices.contains(column), columns[column].indices.contains(row) else { return nil }
        return columns[column][row]
    }

    func display(row: Int, column: Int) -> String {
        conversionLock.lock()
        defer { conversionLock.unlock() }
        if displayCache[column] == nil {
            displayCache[column] = (0..<rowCount).map {
                formatted(row: $0, column: column, forCopy: false)
            }
        }
        return displayCache[column]?[row] ?? ""
    }

    func copiedValue(row: Int, column: Int) -> String {
        conversionLock.lock()
        defer { conversionLock.unlock() }
        if copiedDisplayCache[column] == nil {
            copiedDisplayCache[column] = (0..<rowCount).map {
                formatted(row: $0, column: column, forCopy: true)
            }
        }
        return copiedDisplayCache[column]?[row] ?? ""
    }

    private func formatted(row: Int, column: Int, forCopy: Bool) -> String {
        let columnName = columnNames[column].lowercased()
        let isTimeColumn = Self.isTimeColumn(columnName)
        switch value(row: row, column: column) {
        case .string(let text):
            if isTimeColumn, let date = TableValueFormatter.parseDate(text) {
                return forCopy ? TableValueFormatter.dateCopy(date) : TableValueFormatter.dateDisplay(date)
            }

            return text
        case .number(let value):
            if isTimeColumn, let date = TableValueFormatter.epochDate(
                NSDecimalNumber(decimal: value).doubleValue
            ) {
                return forCopy ? TableValueFormatter.dateCopy(date) : TableValueFormatter.dateDisplay(date)
            }
            return TableValueFormatter.numberDisplay(NSDecimalNumber(decimal: value).doubleValue)
        case .bool(let value):
            return value ? "true" : "false"
        case .array(let values):
            return values.map(String.init(describing:)).joined(separator: ", ")
        case .object(let fields):
            return (try? JSONValue.object(fields).encodedText(pretty: false)) ?? ""
        case .null, nil:
            return ""
        }
    }

    private static func isTimeColumn(_ name: String) -> Bool {
        ["timestamp", "begintime", "begintimeseconds", "endtime", "endtimeseconds"]
            .contains(name.lowercased())
    }

    var jsonValue: JSONValue {
        .object([
            "rows": .array((0..<rowCount).map { row in
                .object(Dictionary(uniqueKeysWithValues: columnNames.enumerated().compactMap { item in
                    value(row: row, column: item.offset).map { (item.element, $0) }
                }))
            }),
            "facets": .array(facets.map(JSONValue.string)),
            "columns": .array(columnNames.map(JSONValue.string)),
        ])
    }

    func idealWidth(column: Int) -> CGFloat {
        let valueLength = columns[column].prefix(100).map {
            $0.map { value -> Int in
                switch value {
                case .string(let text): return text.count
                case .number(let number): return TableValueFormatter.numberDisplay(
                    NSDecimalNumber(decimal: number).doubleValue
                ).count
                default: return String(describing: value).count
                }

            } ?? 0
        }.max() ?? 0
        return min(320, max(80, CGFloat(max(columnNames[column].count, valueLength)) * 7 + 20))
    }

    func sortedRowIndices(by column: Int, ascending: Bool) -> [Int] {
        (0..<rowCount).sorted { left, right in
            let comparison: ComparisonResult
            switch (value(row: left, column: column), value(row: right, column: column)) {
            case (.number(let a), .number(let b)):
                comparison = a == b ? .orderedSame : a < b ? .orderedAscending : .orderedDescending
            default:
                comparison = display(row: left, column: column)
                    .localizedCaseInsensitiveCompare(display(row: right, column: column))
            }
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
    }

    func copyRows(_ rows: [Int], csv: Bool = false) -> String {
        let values = [columnNames] + rows.map { row in
            columnNames.indices.map { copiedValue(row: row, column: $0) }
        }
        return csv ? TableValueFormatter.csv(values) : TableValueFormatter.tsv(values)
    }

    private let conversionLock = NSLock()
    private var convertedContainer: NrdbResultContainer?
    func resultContainer() -> NrdbResultContainer {
        conversionLock.lock()
        defer { conversionLock.unlock() }
        if let convertedContainer { return convertedContainer }
        let facets = facets.isEmpty ? nil : facets
        let rows = chartRows()
        let result = NrdbResultContainer(sqlRows: rows, facets: facets)
        convertedContainer = result
        return result
    }

    private func chartRows() -> [JSONValue] {
        let timeNames: Set<String> = ["timestamp", "begintime", "begintimeseconds", "date"]
        guard let timeIndex = columnNames.firstIndex(where: {
            timeNames.contains($0.lowercased())
        }) else {
            return (0..<rowCount).map { row in
                .object(Dictionary(uniqueKeysWithValues: columnNames.enumerated().compactMap { item in
                    value(row: row, column: item.offset).map { (item.element, $0) }
                }))
            }
        }
        return (0..<rowCount).map { row in
            var fields = Dictionary(uniqueKeysWithValues: columnNames.enumerated().compactMap { item in
                value(row: row, column: item.offset).map { (item.element, $0) }
            })
            let raw = value(row: row, column: timeIndex)
            let date: Date?
            switch raw {
            case .string(let text): date = TableValueFormatter.parseDate(text)
            case .number(let number):
                date = TableValueFormatter.epochDate(NSDecimalNumber(decimal: number).doubleValue)
            default: date = nil
            }
            if let date {
                fields.removeValue(forKey: columnNames[timeIndex])
                fields["timestamp"] = .number(Decimal(date.timeIntervalSince1970))
            }
            return .object(fields)
        }
    }
}
