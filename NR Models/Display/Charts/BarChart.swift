//
//  ChartViews.swift
//  NR Status
//
//  Created by Eric Baur on 10/10/24.
//

import SwiftUI
import Charts

private struct BarFacetLabelModifier: ViewModifier {
    let label: String?
    let isHorizontal: Bool

    func body(content: Content) -> some View {
        if let label, isHorizontal {
            content.chartYAxisLabel(label)
        } else if let label {
            content.chartXAxisLabel(label)
        } else {
            content
        }
    }
}

struct BarChart: View {
    struct HoverItem: Identifiable {
        var id: String
        var category: String
        var value: Double
        var field: String
    }

    var config: ChartConfiguration
    var categoryAxisVisible = true
    var legendVisibility: Visibility = .automatic
    @State private var hoverItem: HoverItem?
    @State private var hoverLocation: CGPoint?
    
    var resultContainer: NrdbResultContainer {
        config.resultContainer
    }
    
    var switchFieldsAndFacets: Bool { config.bar.pivotData }

    var data: [NrdbResults.Datum] { resultContainer.results.data }
    var metadata: NrdbMetadata { resultContainer.metadata }
    
    var selectedFacets: [String] { config.facets.selected }
    var selectedFields: [String] { config.selectedFields }
    
    var dimensionOne: [String] { switchFieldsAndFacets ? selectedFacets : selectedFields }
    var dimensionTwo: [String] { switchFieldsAndFacets ? selectedFields : selectedFacets}
    
    var filteredData: [NrdbResults.Datum] {
        if switchFieldsAndFacets {
            return data
        } else {
            return data.filter {
                $0.facet == nil || selectedFacets.contains($0.facet!)
            }

            var isHorizontal: Bool { config.bar.isHorizontal }

            var generalFacetLabel: String? {
                if let facetNames = metadata.facets, let name = facetNames.first, !name.isEmpty {
                    return name
                }
                return resultContainer.isFaceted ? "Facet" : nil
            }

            var hoverItems: [HoverItem] {
                var items: [HoverItem] = []
                for datum in filteredData {
                    for field in selectedFields {
                        let value = datum.numberFields[field] ?? 0
                        let category: String?
                        if switchFieldsAndFacets {
                            category = field
                        } else if resultContainer.isFaceted {
                            category = datum.facet
                        } else if resultContainer.isMultiFaceted {
                            category = datum.facets?.dropFirst().first
                        } else {
                            category = datum.isTimeseries ? field : nil
                        }
                        if let category {
                            items.append(HoverItem(
                                id: "\(category)-\(field)-\(datum.id)",
                                category: category,
                                value: value,
                                field: field
                            ))
                        }
                    }
                }
                return items
            }

            private func nearestHoverItem(at location: CGPoint, proxy: ChartProxy, size: CGSize) -> HoverItem? {
                guard !hoverItems.isEmpty else { return nil }
                var nearest: HoverItem?
                var nearestDistance = CGFloat.greatestFiniteMagnitude

                for item in hoverItems {
                    let categoryPosition: CGPoint?
                    if isHorizontal {
                        if let y = proxy.position(forY: item.category) {
                            categoryPosition = CGPoint(x: 0, y: y)
                        } else {
                            categoryPosition = nil
                        }
                    } else if let x = proxy.position(forX: item.category) {
                        categoryPosition = CGPoint(x: x, y: 0)
                    } else {
                        categoryPosition = nil
                    }
                    guard let categoryPosition else { continue }

                    let valuePosition: CGFloat?
                    if isHorizontal {
                        valuePosition = proxy.position(forX: item.value)
                    } else {
                        valuePosition = proxy.position(forY: item.value)
                    }
                    guard let valuePosition else { continue }

                    let distance: CGFloat
                    if isHorizontal {
                        distance = hypot(location.x - valuePosition, location.y - categoryPosition.y)
                    } else {
                        distance = hypot(location.x - categoryPosition.x, location.y - valuePosition)
                    }
                    if distance < nearestDistance {
                        nearest = item
                        nearestDistance = distance
                    }
                }
                return nearest
            }

            static func exactValue(_ value: Double) -> String {
                value.formatted(.number)
            }
        }
    }

    var categoryAxisValues: [String] {
        guard !resultContainer.isTimeseries else { return [] }
        var seen = Set<String>()
        let values: [String]
        if switchFieldsAndFacets {
            values = selectedFields
        } else if resultContainer.isFaceted {
            values = filteredData.compactMap(\.facet)
        } else if resultContainer.isMultiFaceted {
            values = filteredData.compactMap { $0.facets?.dropFirst().first }
        } else {
            return []
        }
        return values.filter { seen.insert($0).inserted }
    }

    static func wrappedAxisLabel(_ value: String) -> String {
        value.reduce(into: "") { result, character in
            result.append(character)
            if "/\\_-.".contains(character) { result.append("\u{200B}") }
        }
    }

    var effectiveLegendVisibility: Visibility {
        guard legendVisibility == .automatic, categoryAxisVisible, !switchFieldsAndFacets else {
            return legendVisibility
        }
        let rows = filteredData
        let repeatsCategories = !rows.isEmpty && rows.allSatisfy { !$0.isTimeseries && $0.isFaceted }
        return repeatsCategories ? .hidden : .automatic
    }

    func seriesNames(for field: String, in datum: NrdbResults.Datum ) -> (String,String) {
        let prefix = datum.isComparable ? "\(datum.comparison): " : ""
        let facetPrefix = datum.isFaceted ? "Facet" : "Data"
        
        let groupName = facetPrefix
        let fieldName: String
        if let facet = datum.facet {
            fieldName = "\(prefix)\(facet)(\(field))"
        } else {
            fieldName = "\(prefix)\(field)"
        }
        
        return (groupName, fieldName)
    }

    @ChartContentBuilder
    func timeseriesBar(for field: String, in datum: NrdbResults.Datum) -> some ChartContent {
        let series = seriesNames(for: field, in: datum)
        let bar: BarMark
        if isHorizontal {
            bar = BarMark(
                x: .value(field, datum.numberFields[field] ?? 0),
                y: .value("Timestamp", resultContainer.comparisonDate(for: datum) ?? datum.beginTime!)
            )
            .foregroundStyle(by: .value(series.0, series.1))
        } else {
            bar = BarMark(
                x: .value("Timestamp", resultContainer.comparisonDate(for: datum) ?? datum.beginTime!),
                y: .value(field, datum.numberFields[field] ?? 0)
            )
            .foregroundStyle(by: .value(series.0, series.1))
        }

        if resultContainer.isComparable {
            bar.position(by: .value("Comparison", datum.comparison.rawValue))
        } else {
            bar
        }
    }
    
    private var chart: some View {
        Chart(filteredData) { datum in
            if datum.isTimeseries {
                ForEach(selectedFields, id: \.self) { fieldName in
                    timeseriesBar(for: fieldName, in: datum)
                }
            } else if switchFieldsAndFacets {
                ForEach(selectedFields, id:\.self) { fieldName in
                    if let facet = datum.facet {
                        if selectedFacets.contains(facet) {
                            let bar = isHorizontal
                                ? BarMark(
                                    x: .value(facet, datum.numberFields[fieldName] ?? 0),
                                    y: .value("Field", fieldName)
                                )
                                : BarMark(
                                    x: .value("Field", fieldName),
                                    y: .value(facet, datum.numberFields[fieldName] ?? 0)
                                )
                            bar.foregroundStyle(by: .value(Text(verbatim: facet), facet))
                        }
                    }
                }
            } else {
                ForEach(selectedFields, id:\.self) { fieldName in
                    if resultContainer.isFaceted, let facet = datum.facet {
                        let bar = isHorizontal
                            ? BarMark(
                                x: .value(fieldName, datum.numberFields[fieldName] ?? 0),
                                y: .value("Facet", facet)
                            )
                            : BarMark(
                                x: .value("Facet", facet),
                                y: .value(fieldName, datum.numberFields[fieldName] ?? 0)
                            )
                        bar
                            .foregroundStyle(by: .value(Text(verbatim: facet), facet))
                            .annotation(position: isHorizontal ? .top : .automatic) {
                                if isHorizontal {
                                    Text(Self.wrappedAxisLabel(facet))
                                        .font(.caption2)
                                        .lineLimit(2)
                                }
                            }
                    } else if resultContainer.isMultiFaceted, let facets = datum.facets, facets.count >= 2 {
                        let bar = isHorizontal
                            ? BarMark(
                                x: .value(fieldName, datum.numberFields[fieldName] ?? 0),
                                y: .value("Facet", facets[1])
                            )
                            : BarMark(
                                x: .value("Facet", facets[1]),
                                y: .value(fieldName, datum.numberFields[fieldName] ?? 0)
                            )
                        bar
                            .foregroundStyle(by: .value("Facet", facets[0]))
                            .annotation(position: isHorizontal ? .top : .automatic) {
                                if isHorizontal {
                                    Text(Self.wrappedAxisLabel(facets[1]))
                                        .font(.caption2)
                                        .lineLimit(2)
                                }
                            }
                    }
                }
            }
        }
        .chartLegend(effectiveLegendVisibility)
        .chartYAxis(isHorizontal ? .hidden : .automatic)
        .chartXAxis(isHorizontal ? .automatic : .automatic)
        .modifier(BarFacetLabelModifier(
            label: generalFacetLabel,
            isHorizontal: isHorizontal
        ))
    }

    var body: some View {
    let overlaid = chart
        .chartOverlay { proxy in
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                hoverLocation = location
                                hoverItem = nearestHoverItem(
                                    at: location,
                                    proxy: proxy,
                                    size: geometry.size
                                )
                            case .ended:
                                hoverItem = nil
                                hoverLocation = nil
                            }
                            }
                    if let hoverItem, let hoverLocation {
                        Text(Self.exactValue(hoverItem.value))
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                            .position(
                                x: min(max(32, hoverLocation.x), geometry.size.width - 32),
                                y: max(16, hoverLocation.y - 24)
                            )
                        }
                    }
                }
        }

        if isHorizontal || categoryAxisValues.isEmpty {
        overlaid
        } else {
        overlaid.chartXAxis {
                AxisMarks(values: categoryAxisValues) { value in
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel {
                        if let label = value.as(String.self) {
                            Text(Self.wrappedAxisLabel(label))
                                .font(.caption2)
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                                .frame(width: 96)
                        }
                    }
                }
            }
        }
}

#Preview("Timeseries (faceted)") {
    // not really a good example of a *useful* bar chart, but the data is shaped the way I want
    if let single = ChartSamples.sampleData(facet: .single, size: .medium, statistics: false) {
//        ConfigurableChartView(config: ChartConfiguration(resultContainer: single))
        BarChart(config: ChartConfiguration(resultContainer: single))
            .chartLegend(.hidden)
    } else {
        Text("No sample data")
    }
}

#Preview("Single facet (small)") {
    if let single = ChartSamples.sampleData(facet: .single, timeseries: false, comparable: false, size: .small) {
        Text("data \(single.results.data.count)")
        BarChart(config: .init(resultContainer: single))
    } else {
        Text("No sample data")
        Text(ChartSamples.sampleFilename(facet: .single, timeseries: false, comparable: false, size: .small))
    }
}

#Preview("Double facet (small)") {
    if let double = ChartSamples.sampleData(facet: .multi, timeseries: false, comparable: false, size: .small) {
        BarChart(config: .init(resultContainer: double))
    } else {
        Text("No sample data")
        Text(ChartSamples.sampleFilename(facet: .multi, timeseries: false, comparable: false, size: .small))
    }
}
