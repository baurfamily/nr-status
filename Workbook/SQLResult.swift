import Foundation

final class SQLResult: @unchecked Sendable {
    let columnNames: [String]
    let columns: [[JSONValue?]]
    let rowCount: Int
    let facets: [String]

    init(value: JSONValue) {
        let values: [JSONValue]
        if case .array(let rows) = value["rows"] { values = rows } else { values = [] }
        let names: [String] = {
            guard case .object(let first) = values.first else { return [] }
            return first.keys.sorted()
        }()
        columnNames = names
        rowCount = values.count
        columns = names.map { name in
            values.map { value in
                guard case .object(let fields) = value else { return nil }
                return fields[name]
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
        columnNames.contains(where: { ["timestamp", "begintime", "begintimeseconds"].contains($0.lowercased()) })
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

    var jsonValue: JSONValue {
        .object([
            "rows": .array((0..<rowCount).map { row in
                .object(Dictionary(uniqueKeysWithValues: columnNames.enumerated().compactMap { item in
                    value(row: row, column: item.offset).map { (item.element, $0) }
                }))
            }),
            "facets": .array(facets.map(JSONValue.string)),
        ])
    }

    private let conversionLock = NSLock()
    private var convertedContainer: NrdbResultContainer?
    func resultContainer() -> NrdbResultContainer {
        conversionLock.lock()
        defer { conversionLock.unlock() }
        if let convertedContainer { return convertedContainer }
        let facets = facets.isEmpty ? nil : facets
        let rows: [JSONValue]
        if case .array(let values) = jsonValue["rows"] { rows = values } else { rows = [] }
        let result = NrdbResultContainer(sqlRows: rows, facets: facets)
        convertedContainer = result
        return result
    }
}
