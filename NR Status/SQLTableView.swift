import SwiftUI
import AppKit

struct SQLTableView: View {
    let result: SQLResult
    @State private var selection = Set<Int>()
    @State private var sortOrder: [ColumnComparator] = []

    private struct Row: Identifiable {
        let id: Int
    }

    private struct ColumnComparator: SortComparator, Hashable, @unchecked Sendable {
        let id: Int
        let values: [JSONValue?]
        var order: SortOrder = .forward

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.order == rhs.order
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
            hasher.combine(order)
        }

        func compare(_ lhs: Row, _ rhs: Row) -> ComparisonResult {
            let result: ComparisonResult
            switch (values[lhs.id], values[rhs.id]) {
            case (.number(let left), .number(let right)):
                result = left == right ? .orderedSame
                    : left < right ? .orderedAscending : .orderedDescending
            default:
                result = display(values[lhs.id]).localizedCaseInsensitiveCompare(display(values[rhs.id]))
            }
            guard order == .reverse else { return result }
            switch result {
            case .orderedAscending: return .orderedDescending
            case .orderedDescending: return .orderedAscending
            case .orderedSame: return .orderedSame
            }
        }

        private func display(_ value: JSONValue?) -> String {
            switch value {
            case .string(let value): return value
            case .number(let value): return TableValueFormatter.numberDisplay(
                NSDecimalNumber(decimal: value).doubleValue
            )
            case .bool(let value): return value ? "true" : "false"
            case .null, nil: return ""
            default: return String(describing: value)
            }
        }
    }

    var body: some View {
        Table(selection: $selection, sortOrder: $sortOrder) {
            TableColumnForEach(Array(result.columnNames.enumerated()), id: \.offset) { item in
                TableColumn(item.element, sortUsing: ColumnComparator(
                    id: item.offset, values: result.columns[item.offset]
                )) { (row: Row) in
                    Text(result.display(row: row.id, column: item.offset))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .contextMenu {
                            Button("Copy Cell") {
                                copy(text: result.copiedValue(row: row.id, column: item.offset))
                            }
                            Button("Copy Row as TSV") { copy(rows: [row.id]) }
                            Button("Copy Column as TSV") { copyColumn(item.offset) }
                        }
                }
                .width(min: 70, ideal: result.idealWidth(column: item.offset), max: 360)
            }
        } rows: {
            ForEach(sortedRows)
        }
        .contextMenu(forSelectionType: Int.self) { ids in
            Button("Copy Selected Rows as TSV") { copy(rows: ids) }
            Button("Copy Selected Rows as CSV") { copy(rows: ids, csv: true) }
            if !sortOrder.isEmpty { Button("Restore Source Order") { sortOrder = [] } }
        }
        .onKeyPress("c", phases: .down) { press in
            guard press.modifiers.contains(.command), !selection.isEmpty else { return .ignored }
            copy(rows: selection)
            return .handled
        }
        .onChange(of: sortOrder) { oldValue, newValue in
            guard let old = oldValue.first, let new = newValue.first,
                  old.id == new.id, old.order == .reverse, new.order == .forward
            else { return }
            sortOrder = []
        }
    }

    private var rows: [Row] {
        (0..<result.rowCount).map(Row.init)
    }

    private var sortedRows: [Row] {
        rows.sorted(using: sortOrder)
    }

    private func copy(rows ids: Set<Int>, csv: Bool = false) {
        let values = [result.columnNames] + sortedRows.filter { ids.contains($0.id) }.map { row in
            result.columnNames.indices.map { result.copiedValue(row: row.id, column: $0) }
        }
        guard values.count > 1 else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            csv ? TableValueFormatter.csv(values) : TableValueFormatter.tsv(values),
            forType: .string
        )
    }

    private func copyColumn(_ column: Int) {
        copy(text: TableValueFormatter.tsv(
            [[result.columnNames[column]]] +
            sortedRows.map { [result.copiedValue(row: $0.id, column: column)] }
        ))
    }

    private func copy(text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
