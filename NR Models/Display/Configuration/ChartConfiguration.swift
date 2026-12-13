//
//  ChartViews.swift
//  NR Status
//
//  Created by Eric Baur on 10/13/24.
//

import AppIntents
import SwiftUI

struct SelectableField: Identifiable, Hashable {
    let id: String
    var isSelected: Bool = true
    
    static func wrap(_ values: [String]) -> [Self] {
        return values.map { Self(id: $0) }
    }
}

@Observable
class ChartConfiguration {
    static let pointsPerLine: CGFloat = 15

    static func lines(forHeight height: CGFloat) -> Int {
        max(1, Int((height / pointsPerLine).rounded()))
    }

    var resultContainer: NrdbResultContainer
    var chartType: ChartType?
    var heightInLines: Int?

    // Twenty display lines preserve the notebook's original 300-point chart height.
    var documentHeight: CGFloat? {
        if let heightInLines { return CGFloat(heightInLines) * Self.pointsPerLine }
        return chartType == .billboard ? nil : 300
    }
    
    var facets: FacetsConfiguration
    
    var timeseries: TimeseriesConfiguration = .init()
    var billboard: BillboardConfiguration = .init()
    var pie: PieCharConfiguration = .init()
    var bar: BarChartConfiguration = .init()
    var plot: ScatterPlotConfig
    var allFields: [SelectableField] = []
    var fields: [SelectableField] = []
    
    var selectedFields: [String] {
        fields.filter(\.isSelected).map(\.id)
    }
    
    var chartTypes: [ChartType] {
        ChartType.cases(for: resultContainer)
    }
    
    init(resultContainer: NrdbResultContainer) {
        self.resultContainer = resultContainer
        
        self.allFields = SelectableField.wrap( resultContainer.fieldNames.sorted() )
        self.fields = SelectableField.wrap( resultContainer.numberFieldNames.sorted() )
        self.facets = FacetsConfiguration(resultContainer: resultContainer)
        
        // must be last properties set
        self.plot = .init(fields: resultContainer.numberFieldNames)
        self.chartType = chartTypes.first
    }
    
    func updateResults(_ newResultContainer: NrdbResultContainer) {
        let wasTablePreferred = resultContainer.prefersTable
        self.resultContainer = newResultContainer
        self.allFields = SelectableField.wrap( resultContainer.fieldNames.sorted() )
        self.fields = SelectableField.wrap( newResultContainer.numberFieldNames.sorted() )
        self.facets = FacetsConfiguration(resultContainer: newResultContainer)
        self.plot = .init(fields: newResultContainer.numberFieldNames)
        
        // switch to a table when the data newly becomes non-chartable
        if newResultContainer.prefersTable && !wasTablePreferred {
            self.chartType = .table
            return
        }
        
        // the current type may not be able to render the new shape of data
        if let chartType, chartTypes.contains(chartType) { return }
        self.chartType = chartTypes.first
    }
}

struct FacetsConfiguration {
    var all: [SelectableField] = []
    var selected: [String] {
        all.filter(\.isSelected).map(\.id)
    }
    
    init(resultContainer: NrdbResultContainer) {
        self.all = SelectableField.wrap( resultContainer.allFacets.sorted() )
    }
}

struct TimeseriesConfiguration {
    var showDataPoints: Bool = false
    var showLines: Bool = true
    var isStacked: Bool = false
    var isSmoothed: Bool = true
}

struct PieCharConfiguration {
    var isDonut: Bool = true
    var isSeparated: Bool = true
    var otherThreshold: Int = 10
}

struct BarChartConfiguration {
    var pivotData: Bool = false
    var isHorizontal: Bool = false
    var valuePlacement: BarValuePlacement = .endAligned
    var otherThreshold: Int = 10
}

enum BarValuePlacement: String, CaseIterable, Identifiable {
    case endAligned
    case adaptive
    case hidden

    var id: Self { self }
    var title: String {
        switch self {
        case .endAligned: "End aligned"
        case .adaptive: "Adaptive"
        case .hidden: "Hidden"
        }
    }
    var attribute: String? {
        switch self {
        case .endAligned: nil
        case .adaptive: "values-adaptive"
        case .hidden: "values-hidden"
        }
    }
}

struct ScatterPlotConfig {
    var colorFacets: Bool = true
    var xLogScale: Bool = false
    var yLogScale: Bool = false
    
    var xField: String?
    var yField: String?
    
    var colorField: String?
    var sizeField: String?

    init(fields: [String]) {
        // this can't be used if there are less than 2 fields
        // it's probably somewhat unpredictable what order these end up in
        if fields.count >= 3 {
            xField = fields[0]
            yField = fields[1]
            sizeField = fields[2]
        } else if fields.count == 2 {
            xField = fields[0]
            yField = fields[1]
        }
    }
}

struct BillboardConfiguration {
    enum GaugeStyle : String, CaseIterable, AppEnum {
        static var typeDisplayRepresentation: TypeDisplayRepresentation = "Gauge Style"
        
        static var caseDisplayRepresentations: [GaugeStyle : DisplayRepresentation]  = [
            .linear: .init(stringLiteral: "Linear"),
            .compactLinear: .init(stringLiteral: "Compact Linear"),
            .linearCapacity: .init(stringLiteral: "Linear Capacity"),
            .circular: .init(stringLiteral: "Speedometer"),
            .circularCapacity: .init(stringLiteral: "Circular")
        ]
        
        case linear, compactLinear, linearCapacity, circular, circularCapacity
    }
    var showGauge: Bool = false
    var gaugeMax: Double = 100
    var gaugeStyle: BillboardConfiguration.GaugeStyle = .linear
}
