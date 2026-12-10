import SwiftUI

struct ChartAvailabilityHelp: View {
    let availability: ChartAvailability

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Chart availability")
                .font(.headline)
            Text(
                "\(availability.rowCount) rows · \(availability.numericFieldCount) numeric fields"
                + (availability.hasTimestamp ? " · time column found" : "")
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            ForEach(ChartType.allCases, id: \.self) { type in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: availability.availableTypes.contains(type)
                          ? "checkmark.circle.fill" : "minus.circle")
                        .foregroundStyle(availability.availableTypes.contains(type) ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(type.rawValue.capitalized)
                            .fontWeight(.medium)
                        Text(availability.explanation(for: type) ?? requirement(type))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            Text(sourceGuidance)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("SQL mapping can be overridden with x:, series:, facet:, and value: in cell configuration.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(width: 390, alignment: .leading)
        .padding()
    }

    private func requirement(_ type: ChartType) -> String {
        switch type {
        case .table: "Always available for a tabular result."
        case .line: "Needs a timestamp/date column and at least one numeric series."
        case .plot: "Needs at least two numeric fields."
        case .bar: "Needs at least one numeric value; facets and time buckets are optional."
        case .pie: "Needs a numeric value and a useful category/facet."
        case .billboard: "Best for a small numeric aggregate."
        }
    }

    private var sourceGuidance: String {
        switch availability.kind {
        case .sql:
            return "SQL: select a timestamp/date column plus numeric series; use GROUP BY for dense events."
        case .lua:
            return "Lua: return rows with timestamp, beginTimeSeconds, facet, and numeric fields as needed."
        case .nrql:
            return "NRQL: use TIMESERIES for Line/Bar, FACET for categories, and numeric aggregates for Plot/Pie/Billboard."
        case .nerdgraph:
            return "GraphQL results need a tabular binding before chart types are available."
        case .markdown, .config:
            return ""
        }
    }
}
