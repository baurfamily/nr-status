//
//  TableChart.swift
//  NR Status
//
//  Created by Eric Baur on 10/26/24.
//

import SwiftUI
import AppKit

struct TableChart : View {
    var config: ChartConfiguration
    var isWidget = false
    @State private var selection = Set<Int>()
    @State private var sortOrder: [RowComparator] = []
    
    var resultContainer: NrdbResultContainer {
        config.resultContainer
    }

    struct FacetColumn: Hashable {
        let index: Int
        let title: String
    }

    var facetColumns: [FacetColumn] {
        let count = resultContainer.data.first.map {
            $0.facets?.count ?? ($0.facet == nil ? 0 : 1)
        } ?? 0
        let names = resultContainer.metadata.facets ?? []
        return (0..<count).map { index in
            let title = index < names.count && !names[index].isEmpty
                ? names[index]
                : count == 1 ? "Facet" : "Facet \(index + 1)"
            return FacetColumn(index: index, title: title)
        }
    }

    func facetValue(at index: Int, in datum: NrdbResults.Datum) -> String {
        if let facets = datum.facets {
            return facets.indices.contains(index) ? facets[index] : ""
        }
        return index == 0 ? datum.facet ?? "" : ""
    }

    private func isFacetEcho(_ field: String) -> Bool {
        guard !facetColumns.isEmpty else { return false }
        var matched = false
        for datum in resultContainer.data {
            guard let value = datum.stringFields[field] else { continue }
            let facetValues = datum.facets ?? [datum.facet].compactMap { $0 }
            guard facetValues.contains(value) else { return false }
            matched = true
        }
        return matched
    }
    
    func value(for field: String, in datum: NrdbResults.Datum?) -> String {
        guard let datum else { return "" }
        var result: String
        
        if datum.numberFields.keys.contains(field) {
            result = datum.numberFields[field].map(TableValueFormatter.numberDisplay) ?? ""
        } else {
            result = String(datum.stringFields[field] ?? "")
        }
        
        return result
    }
    
    // row ids are positional: event timestamps (and other derived ids) can repeat,
    // and duplicate ids crash Table
    struct Row : Identifiable {
        let id: Int
        let current: NrdbResults.Datum?
        let previous: NrdbResults.Datum?

        var datum: NrdbResults.Datum { (current ?? previous)! }
    }

    private struct ComparisonKey: Hashable {
        let date: Date?
        let duration: TimeInterval?
        let facets: [String]
    }

    private struct Pair {
        var current: [NrdbResults.Datum] = []
        var previous: [NrdbResults.Datum] = []
    }

    var rows: [Row] {
        guard resultContainer.isComparable else {
            return resultContainer.data.enumerated().map {
                Row(id: $0.offset, current: $0.element, previous: nil)
            }

        }

        var keys: [ComparisonKey] = []
        var pairs: [ComparisonKey: Pair] = [:]
        for datum in resultContainer.data {
            let key = ComparisonKey(
                date: resultContainer.comparisonDate(for: datum),
                duration: datum.beginTime.flatMap { begin in
                    datum.endTime?.timeIntervalSince(begin)
                },
                facets: datum.facets ?? [datum.facet].compactMap { $0 }
            )
            if pairs[key] == nil {
                keys.append(key)
                pairs[key] = Pair()
            }
            if datum.comparison == .current {
                pairs[key]!.current.append(datum)
            } else {
                pairs[key]!.previous.append(datum)
            }
        }

        // Pair duplicate keys by occurrence without discarding any source rows.
        var rows: [Row] = []
        for key in keys {
            let pair = pairs[key]!
            for index in 0..<max(pair.current.count, pair.previous.count) {
                rows.append(Row(
                    id: rows.count,
                    current: index < pair.current.count ? pair.current[index] : nil,
                    previous: index < pair.previous.count ? pair.previous[index] : nil
                ))
            }
        }
        return rows
    }

    private var sortedRows: [Row] {
        rows.sorted(using: sortOrder)
    }

    private struct Column: Hashable {
        let field: String
        let comparison: NrdbResults.Datum.Comparison?

        var title: String {
            guard let comparison else { return field }
            return "\(field) (\(comparison == .current ? "Current" : "Previous"))"
        }

    }

    private var columns: [Column] {
        resultContainer.fieldNames.filter { !isFacetEcho($0) }.flatMap { field in
            if resultContainer.isComparable {
                return [
                    Column(field: field, comparison: .current),
                    Column(field: field, comparison: .previous)
                ]
            }
            return [Column(field: field, comparison: nil)]
        }
    }

    private struct RowComparator: SortComparator, Sendable {
        let field: String
        let previous: Bool
        let timestamp: Bool
        var order: SortOrder = .forward

        func compare(_ lhs: Row, _ rhs: Row) -> ComparisonResult {
            let result: ComparisonResult
            let left = previous ? lhs.previous : lhs.current
            let right = previous ? rhs.previous : rhs.current
            if timestamp {
                let leftDate = left.flatMap { $0.timestamp ?? $0.beginTime }
                let rightDate = right.flatMap { $0.timestamp ?? $0.beginTime }
                result = leftDate == rightDate ? .orderedSame
                    : (leftDate ?? .distantPast) < (rightDate ?? .distantPast)
                        ? .orderedAscending : .orderedDescending
            } else if let leftNumber = left?.numberFields[field],
                      let rightNumber = right?.numberFields[field] {
                result = leftNumber == rightNumber ? .orderedSame
                    : leftNumber < rightNumber ? .orderedAscending : .orderedDescending
            } else {
                result = (left.map { display(field, in: $0) } ?? "")
                    .localizedCaseInsensitiveCompare(
                        right.map { display(field, in: $0) } ?? ""
                    )
            }
            guard order == .reverse else { return result }
            switch result {
            case .orderedAscending: return .orderedDescending
            case .orderedDescending: return .orderedAscending
            case .orderedSame: return .orderedSame
            }
        }

        private func display(_ field: String, in datum: NrdbResults.Datum?) -> String {
            guard let datum else { return "" }
            if let number = datum.numberFields[field] {
                return TableValueFormatter.numberDisplay(number)
            }
            return datum.stringFields[field] ?? ""
        }
    }
    var body: some View {
        if isWidget {
            widgetTable
        } else {
            nativeTable
        }
    }

    var widgetHeadings: [String] {
        (resultContainer.isTimeseries || resultContainer.isEvents ? ["Timestamp"] : [])
            + facetColumns.map(\.title)
            + columns.map(\.title)
    }

    func widgetValues(for row: Row) -> [String] {
        var values: [String] = []
        if resultContainer.isTimeseries || resultContainer.isEvents {
            values.append(resultContainer.comparisonDate(for: row.datum)
                .map(TableValueFormatter.dateDisplay) ?? "")
        }
        values.append(contentsOf: facetColumns.map { facetValue(at: $0.index, in: row.datum) })
        return values + columns.map { column in
            value(for: column.field, in: column.comparison == .previous ? row.previous : row.current)
        }
    }

    private var widgetTable: some View {
        GeometryReader { geometry in
            let headings = widgetHeadings
            let rowHeight: CGFloat = 22
            let capacity = max(0, Int((geometry.size.height - rowHeight) / rowHeight))
            let visibleCount = rows.count > capacity ? max(0, capacity - 1) : capacity
            let width = max(1, (geometry.size.width - CGFloat(max(0, headings.count - 1)) * 6) / CGFloat(max(1, headings.count)))
            VStack(alignment: .leading, spacing: 0) {
                Grid(horizontalSpacing: 6, verticalSpacing: 0) {
                    GridRow {
                        ForEach(headings.indices, id: \.self) { index in
                            Text(headings[index]).fontWeight(.semibold)
                                .frame(width: width, height: rowHeight, alignment: .leading)
                        }
                    }
                    .foregroundStyle(.secondary)
                    ForEach(rows.prefix(visibleCount)) { row in
                        let values = widgetValues(for: row)
                        GridRow {
                            ForEach(values.indices, id: \.self) { index in
                                Text(values[index])
                                    .monospacedDigit()
                                    .frame(width: width, height: rowHeight, alignment: .leading)
                            }
                        }
                        .background(row.id.isMultiple(of: 2) ? Color.primary.opacity(0.04) : .clear)
                    }
                }
                if rows.count > visibleCount {
                    Text("\(rows.count - visibleCount) more rows")
                        .foregroundStyle(.secondary)
                        .frame(height: rowHeight)
                }
            }
            .font(.caption2)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .clipped()
        }
    }

    private var nativeTable: some View {
        // the column set varies with the query; rebuild the table when it changes
        Table(selection: $selection, sortOrder: $sortOrder) {
            if resultContainer.isTimeseries || resultContainer.isEvents {
                TableColumn("Timestamp", sortUsing: RowComparator(
                    field: "timestamp", previous: false, timestamp: true
                )) { (row: Row) in
                    if let date = resultContainer.comparisonDate(for: row.datum) {
                        Text(TableValueFormatter.dateDisplay(date))
                            .help(TableValueFormatter.dateCopy(date))
                    }
                }
            }
            TableColumnForEach(facetColumns, id: \.self) { facet in
                TableColumn(facet.title) { (row: Row) in
                    Text(facetValue(at: facet.index, in: row.datum))
                }
            }
            TableColumnForEach(columns, id: \.self) { column in
                TableColumn(column.title, sortUsing: RowComparator(
                    field: column.field, previous: column.comparison == .previous, timestamp: false
                )) { (row: Row) in
                    let datum = column.comparison == .previous ? row.previous : row.current
                    Text(value(for: column.field, in: datum))
                        .help(datum?.date?.formatted() ?? "")
                        .contextMenu {
                            Button("Copy Cell") { copy(text: value(for: column.field, in: datum)) }
                            Button("Copy Row as TSV") { copy(rows: [row.id]) }
                            Button("Copy Column as TSV") { copyColumn(column) }
                        }
                }
                .width(min: 70, ideal: idealWidth(for: column), max: 360)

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
        .id(resultContainer.fieldNames)
        .id(resultContainer.isComparable)
        .id(resultContainer.isTimeseries || resultContainer.isEvents)
        .id(facetColumns)
        .onChange(of: sortOrder) { oldValue, newValue in
            guard let old = oldValue.first, let new = newValue.first,
                  old.field == new.field,
                  old.previous == new.previous,
                  old.timestamp == new.timestamp,
                  old.order == .reverse, new.order == .forward
            else { return }
            Task { @MainActor in sortOrder = [] }
        }
    }

    private func copy(rows ids: Set<Int>, csv: Bool = false) {
        let chosen = sortedRows.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let hasTimestamp = resultContainer.isTimeseries || resultContainer.isEvents
        let header = (hasTimestamp ? ["Timestamp"] : [])
            + facetColumns.map(\.title)
            + columns.map(\.title)
        let data = [header] + chosen.map(rowValues)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            csv ? TableValueFormatter.csv(data) : TableValueFormatter.tsv(data),
            forType: .string
        )
    }

    private func rowValues(_ row: Row) -> [String] {
        var prefix: [String]
        if resultContainer.isTimeseries || resultContainer.isEvents {
            prefix = [resultContainer.comparisonDate(for: row.datum)
                .map(TableValueFormatter.dateCopy) ?? ""]
        } else {
            prefix = []
        }
        prefix.append(contentsOf: facetColumns.map { facetValue(at: $0.index, in: row.datum) })
        return prefix + columns.map {
            value(for: $0.field, in: $0.comparison == .previous ? row.previous : row.current)
        }
    }

    private func copyColumn(_ column: Column) {
        let values = [[column.title]] + sortedRows.map { row in
            [value(for: column.field, in: column.comparison == .previous ? row.previous : row.current)]
        }
        copy(text: TableValueFormatter.tsv(values))
    }

    private func copy(text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func idealWidth(for column: Column) -> CGFloat {
        let titleLength = column.title.count
        let sampled = resultContainer.data.prefix(100).map {
            value(for: column.field, in: column.comparison == .previous ? nil : $0).count
        }.max() ?? 0
        return min(320, max(80, CGFloat(max(titleLength, sampled)) * 7 + 20))
    }
}

#Preview("Event data") {
    if let single = ChartSamples.sampleData(facet: .none, timeseries: false, comparable: false, size: .large) {
        Text("data \(single.results.data.count)")
        TableChart(config: .init(resultContainer: single))
    } else {
        Text("No sample data")
        Text(ChartSamples.sampleFilename(facet: .none, timeseries: false, comparable: false, size: .large))
    }
}

#Preview("Single Facet") {
    if let single = ChartSamples.sampleData(facet: .single, timeseries: false, comparable: false, size: .small) {
        Text("data \(single.results.data.count)")
        TableChart(config: .init(resultContainer: single))
    } else {
        Text("No sample data")
        Text(ChartSamples.sampleFilename(facet: .single, timeseries: false, comparable: false, size: .small))
    }
}
