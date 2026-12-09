import Foundation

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

    var availableTypes: [ChartType] {
        let available = options.filter(\.isAvailable).map(\.type)
        return [.table].filter(available.contains) + available.filter { $0 != .table }
    }

    init(result: NrqlQuery, kind: NrqlCellKind) {
        self.kind = kind
        let rows = result.resultRowCount ?? 0
        rowCount = rows
        if case .sqlLoaded(let sqlResult) = result.state {
            let numericCount = sqlResult.numericColumnNames.count
            let hasTime = sqlResult.hasTimeColumn
            numericFieldCount = numericCount
            hasTimestamp = hasTime
            options = ChartType.allCases.map { type in
                let reason = type.availabilityReason(
                    rowCount: rows,
                    numericFieldCount: numericCount,
                    hasTimestamp: hasTime,
                    isEventData: hasTime,
                    isFaceted: !sqlResult.facets.isEmpty,
                    kind: kind
                )
                let wideReason = sqlResult.columnNames.count > 8
                    ? "This wide result has \(sqlResult.columnNames.count) columns; select fewer columns first."
                    : nil
                return Option(type: type, reason: type == .table ? nil : wideReason ?? reason)
            }
            return
        }

        guard let container = result.resultContainer else {
            numericFieldCount = 0
            hasTimestamp = false
            options = [Option(type: .table, reason: nil)]
            return
        }
        let numericCount = container.numberFieldNames.count
        let hasTime = container.isTimeseries || container.isEvents
        numericFieldCount = numericCount
        hasTimestamp = hasTime
        let available = Set(ChartType.cases(for: container))
        options = ChartType.allCases.map { type in
            let reason = available.contains(type) ? nil : (
                type.availabilityReason(
                    rowCount: rows,
                    numericFieldCount: numericCount,
                    hasTimestamp: hasTime,
                    isEventData: container.isEvents,
                    isFaceted: container.isFaceted || container.isMultiFaceted,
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
