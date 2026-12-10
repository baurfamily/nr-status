import Foundation

struct ChartShape {
    var prefersTable: Bool
    var isTimeseries = false
    var isEvents = false
    var isComparable = false
    var isFaceted = false
    var isMultiFaceted = false
    var fieldCount = 0
    var numberFieldCount = 0
    var rowCount = 0
    var isSQL = false
}

extension NrdbResultContainer {
    var chartShape: ChartShape {
        ChartShape(
            prefersTable: prefersTable,
            isTimeseries: isTimeseries,
            isEvents: isEvents,
            isComparable: isComparable,
            isFaceted: isFaceted,
            isMultiFaceted: isMultiFaceted,
            fieldCount: fieldNames.count,
            numberFieldCount: numberFieldNames.count,
            rowCount: data.count,
            isSQL: isSQL
        )
    }
}
