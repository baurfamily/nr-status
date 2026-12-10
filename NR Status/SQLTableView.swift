import SwiftUI

struct SQLTableView: View {
    let result: SQLResult

    private struct Row: Identifiable {
        let id: Int
    }

    var body: some View {
        Table(rows) {
            TableColumnForEach(Array(result.columnNames.enumerated()), id: \.offset) { item in
                TableColumn(item.element) { row in
                    Text(display(row.id, column: item.offset))
                        .textSelection(.enabled)
                        .lineLimit(1)
                }
            }
        }
    }

    private var rows: [Row] {
        (0..<result.rowCount).map(Row.init)
    }

    private func display(_ row: Int, column: Int) -> String {
        switch result.value(row: row, column: column) {
        case .string(let value): return value
        case .number(let value): return NSDecimalNumber(decimal: value).stringValue
        case .bool(let value): return value ? "true" : "false"
        case .null, nil: return ""
        case .array(let values): return values.map(String.init(describing:)).joined(separator: ", ")
        case .object(let fields): return String(describing: fields)
        }
    }
}
