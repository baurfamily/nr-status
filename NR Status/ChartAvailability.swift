import Foundation

enum QuickDisplayMode: Hashable, CaseIterable, Identifiable {
    case chart(ChartType), json, hidden

    var id: String {
        switch self {
        case .chart(let type): type.rawValue
        case .json: "json"
        case .hidden: "none"
        }
    }

    var title: String {
        switch self {
        case .chart(let type): type.rawValue.capitalized
        case .json: "JSON"
        case .hidden: "Hidden"
        }
    }

    var systemImage: String {
        switch self {
        case .chart(let type): type.systemImage
        case .json: "curlybraces"
        case .hidden: "eye.slash"
        }
    }

    static var allCases: [QuickDisplayMode] {
        ChartType.allCases.map { .chart($0) } + [.json, .hidden]
    }
}

struct ChartAvailability {
    struct Option: Identifiable {
        let type: ChartType
        let reason: String?
        var id: ChartType { type }
        var isAvailable: Bool { reason == nil }
    }

    let options: [Option]
    let rowCount: Int
    let numericFieldCount: Int
    let hasTimestamp: Bool
    let kind: NrqlCellKind
    let automaticType: ChartType?

    var availableTypes: [ChartType] {
        let available = options.filter(\.isAvailable).map(\.type)
        return [.table].filter(available.contains) + available.filter { $0 != .table }
    }

    var availableModes: [QuickDisplayMode] {
        availableTypes.map(QuickDisplayMode.chart) + [.json]
    }

    init(result: NrqlQuery, kind: NrqlCellKind) {
        self.kind = kind
        let rows = result.resultRowCount ?? 0
        rowCount = rows
        let shape: ChartShape
        let isFaceted: Bool
        if case .sqlLoaded(let sqlResult) = result.state {
            shape = sqlResult.chartShape
            isFaceted = shape.isFaceted || shape.isMultiFaceted
            let numericCount = shape.numberFieldCount
            let hasTime = shape.isTimeseries || shape.isEvents
            numericFieldCount = numericCount
            hasTimestamp = hasTime
            automaticType = .table
        } else if let container = result.resultContainer {
            shape = container.chartShape
            isFaceted = shape.isFaceted || shape.isMultiFaceted
            numericFieldCount = shape.numberFieldCount
            hasTimestamp = shape.isTimeseries || shape.isEvents
            automaticType = kind == .sql
                ? .table
                : ChartConfiguration(resultContainer: container).chartType
        } else {
            numericFieldCount = 0
            hasTimestamp = false
            automaticType = nil
            options = [Option(type: .table, reason: nil)]
            return
        }
        let available = Set(ChartType.cases(for: shape))
        options = ChartType.allCases.map { type in
            let reason = available.contains(type) ? nil : (
                type.availabilityReason(
                    rowCount: rows,
                    numericFieldCount: shape.numberFieldCount,
                    hasTimestamp: shape.isTimeseries || shape.isEvents,
                    isEventData: shape.isEvents,
                    isFaceted: isFaceted,
                    kind: kind
                ) ?? "This result shape is supported only as \(available.map(\.rawValue).sorted().joined(separator: ", "))."
            )
            return Option(type: type, reason: type == .table ? nil : reason)
        }
    }

    func explanation(for type: ChartType) -> String? {
        options.first(where: { $0.type == type })?.reason
    }
}

private extension ChartType {
    func availabilityReason(
        rowCount: Int,
        numericFieldCount: Int,
        hasTimestamp: Bool,
        isEventData: Bool,
        isFaceted: Bool,
        kind: NrqlCellKind
    ) -> String? {
        switch self {
        case .table:
            return nil
        case .line:
            if !hasTimestamp { return "Needs a timestamp or date column." }
            if numericFieldCount == 0 { return "Needs at least 1 numeric series." }
            if kind == .sql, rowCount > 1_000 {
                return "Line is limited to 1,000 rows; this result has \(rowCount). Use Plot for dense data or aggregate first."
            }
        case .plot:
            if numericFieldCount < 2 { return "Needs at least 2 numeric fields; \(numericFieldCount) found." }
        case .bar:
            if numericFieldCount == 0 { return "Needs at least 1 numeric value." }
            if kind == .sql, isEventData, rowCount > 1_000 {
                return "Raw event results over 1,000 rows should be aggregated first."
            }
        case .pie:
            if numericFieldCount == 0 { return "Needs at least 1 numeric value." }
            if !isFaceted { return "Best with a facet/category; aggregate the rows first." }
        case .billboard:
            if numericFieldCount == 0 { return "Needs at least 1 numeric aggregate." }
            if rowCount > 20 { return "Best with a small aggregate result, not \(rowCount) rows." }
        }
        return nil
    }
}
