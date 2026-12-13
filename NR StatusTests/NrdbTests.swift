//
//  NrdbTests.swift
//  NR StatusTests
//

import Testing
import Foundation
import SwiftUI
import AppKit
import Charts
import WidgetKit
@testable import NR_Status

struct NrdbTests {
    private func container(results: String) throws -> NrdbResultContainer {
        let json = #"{"nrql":"SELECT 1","results":\#(results),"metadata":{"facets":null,"timeWindow":null}}"#
        return try JSONDecoder().decode(NrdbResultContainer.self, from: Data(json.utf8))
    }

    @Test func categoryBarLegendsHideOnlyWhenTheAxisAlreadyIdentifiesTheColors() throws {
        let config = ChartConfiguration(resultContainer: try container(results: """
            [{"facet":"API","count":10,"average":5},{"facet":"Web","count":20,"average":8}]
            """))
        #expect(BarChart(config: config).effectiveLegendVisibility == .hidden)
        #expect(BarChart(config: config, categoryAxisVisible: false).effectiveLegendVisibility == .automatic)
        #expect(BarChart(config: config, legendVisibility: .visible).effectiveLegendVisibility == .visible)
        config.bar.pivotData = true
        #expect(BarChart(config: config).effectiveLegendVisibility == .automatic)
        #expect(BarChart(config: config, legendVisibility: .hidden).effectiveLegendVisibility == .hidden)
    }

    @Test func barCategoryLabelsIncludeWrapOpportunities() {
        #expect(BarChart.wrappedAxisLabel("Controller/Migrate_entities") ==
            "Controller/\u{200B}Migrate_\u{200B}entities")
        #expect(BarChart.exactValue(1234.5) == "1,234.5")
    }

    @Test func barFormatAppliesHorizontalOrientation() throws {
        let faceted = try container(results:
            #" [{"facet":"API","count":10},{"facet":"Web","count":20}]"#
        )
        var config = ChartConfiguration(resultContainer: faceted)
        ChartFormat.parseMetadata("chart: bar\nattributes: horizontal").apply(to: config)
        #expect(config.bar.isHorizontal)

        ChartFormat.parseMetadata("chart: bar").apply(to: config)
        #expect(!config.bar.isHorizontal)
    }

    @Test(arguments: [
        ("", BarValuePlacement.endAligned),
        ("values-adaptive", BarValuePlacement.adaptive),
        ("values-hidden", BarValuePlacement.hidden),
        ("unknown-value-placement", BarValuePlacement.endAligned)
    ])
    func barValuePlacementParsesItsAttribute(attribute: String, expected: BarValuePlacement) throws {
        let config = ChartConfiguration(resultContainer: try container(results:
            #" [{"facet":"API","count":10}]"#
        ))
        ChartFormat.parseMetadata(
            "chart: bar\nattributes: [horizontal\(attribute.isEmpty ? "" : ", \(attribute)")]"
        ).apply(to: config)
        #expect(config.bar.valuePlacement == expected)
    }

    @Test func adaptiveHorizontalValuesKeepOneInsideOutsideThreshold() {
        let items = [
            BarChart.HoverItem(id: "large", category: "large", value: 100, field: "count"),
            BarChart.HoverItem(id: "medium", category: "medium", value: 20, field: "count"),
            BarChart.HoverItem(id: "small", category: "small", value: 1, field: "count")
        ]

        let inside = BarChart.adaptiveInsideValueIDs(
            items, availableWidth: 100, domainMin: 0, domainMax: 100
        )
        #expect(inside == ["large"])
    }

    @Test func horizontalBarRowsKeepLongCategoriesAndValuesTogether() throws {
        let config = ChartConfiguration(resultContainer: try container(results: """
            [
                {"facet":"short","count":3},
                {"facet":"Controller/Middleware/Rack/ActionDispatch::RoutingError/call","count":12},
                {"facet":"other","count":-2}
            ]
            """))

        let rows = BarChart(config: config).horizontalRows
        #expect(rows.map(\.id) == [
            "short",
            "Controller/Middleware/Rack/ActionDispatch::RoutingError/call",
            "other"
        ])
        #expect(rows.map { $0.items.map(\.value) } == [[3], [12], [-2]])
    }

    @Test(arguments: [
        #"[{"beginTimeSeconds":100,"endTimeSeconds":160,"facet":"API","count":10}]"#,
        #"[{"facet":["API","200"],"count":10},{"facet":["Web","200"],"count":20}]"#
    ])
    func barLegendsKeepDimensionsNotNamedOnTheCategoryAxis(results: String) throws {
        let config = ChartConfiguration(resultContainer: try container(results: results))
        #expect(BarChart(config: config).effectiveLegendVisibility == .automatic)
    }

    @MainActor @Test func categoryBarsReclaimLegendSpaceInSharedChartRendering() throws {
        let config = ChartConfiguration(resultContainer: try container(results: """
            [{"facet":"API","count":10},{"facet":"Web","count":20}]
            """))
        config.chartType = .bar
        func plotHeight<Content: View>(_ content: Content) throws -> CGFloat {
            var heights: [CGFloat] = []
            let renderer = ImageRenderer(content: content
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        if let frame = proxy.plotFrame {
                            let _ = heights.append(geometry[frame].height)
                        }
                        Color.clear
                    }
                }
                .frame(width: 320, height: 180))
            _ = try #require(renderer.cgImage)
            return try #require(heights.last)
        }
        let withLegend = try plotHeight(BarChart(config: config, legendVisibility: .visible))
        let workbook = try plotHeight(ConfigurableChartView(config: config).withoutConfiguration())
        let widget = try plotHeight(ConfigurableChartView(config: config).widgetSized(for: .systemLarge))
        #expect(workbook > withLegend + 8)
        #expect(abs(widget - workbook) < 1)
    }

    @Test func emptyResultsDoNotCrash() throws {
        let container = try container(results: "[]")

        #expect(container.fieldNames.isEmpty)
        #expect(container.allFacets.isEmpty)
        #expect(container.minDate == nil)
        #expect(container.maxDate == nil)
        #expect(container.dateAdjustment == 0)
    }

    @Test func unsupportedFieldDoesNotDropLaterFields() throws {
        // an array of mixed values isn't decodable; "count" comes after it
        let container = try container(results: #"[{"mixed":[1,"a"],"count":5}]"#)

        #expect(container.data.first?.numberFields["count"] == 5)
        #expect(container.fieldNames == ["count"])
    }

    @Test func fieldNamesAreUniqueAcrossRows() throws {
        let container = try container(results: #"[{"count":1},{"count":2,"average":3}]"#)

        #expect(Set(container.fieldNames) == ["count", "average"])
        #expect(container.fieldNames.count == 2)
    }

    @Test func facetedTimeseriesIdsAreUnique() throws {
        let container = try container(results: """
        [
          {"beginTimeSeconds":100,"endTimeSeconds":160,"facet":"a","count":1},
          {"beginTimeSeconds":100,"endTimeSeconds":160,"facet":"b","count":2}
        ]
        """)

        #expect(Set(container.data.map(\.id)).count == 2)
        #expect(container.allFacets == ["a", "b"])
    }

    @Test func ordinaryAndMultiFacetTablesUseNamedIndividualFacetColumns() throws {
        let single = try JSONDecoder().decode(NrdbResultContainer.self, from: Data(#"""
            {"nrql":"SELECT count(*) FROM Transaction FACET appName",
             "results":[{"facet":"API","appName":"API","count":10},{"facet":"Web","appName":"Web","count":20}],
             "metadata":{"facets":["appName"],"timeWindow":null}}
            """#.utf8))
        let singleTable = TableChart(config: ChartConfiguration(resultContainer: single))
        #expect(singleTable.facetColumns.map(\.title) == ["appName"])
        #expect(singleTable.facetValue(at: 0, in: single.data[0]) == "API")
        #expect(singleTable.widgetHeadings == ["appName", "count"])
        #expect(singleTable.widgetValues(for: singleTable.rows[0]) == ["API", "10"])

        let multiple = try JSONDecoder().decode(NrdbResultContainer.self, from: Data(#"""
            {"nrql":"SELECT count(*) FROM Transaction FACET appName, http.statusCode",
             "results":[
               {"facet":["app","200"],"appName":"app","http.statusCode":"200","count":10},
               {"facet":["web","500"],"appName":"web","http.statusCode":"500","count":20}
             ],
             "metadata":{"facets":["appName","http.statusCode"],"timeWindow":null}}
            """#.utf8))
        let multipleTable = TableChart(config: ChartConfiguration(resultContainer: multiple))
        #expect(multipleTable.facetColumns.map(\.title) == ["appName", "http.statusCode"])
        #expect(multipleTable.facetValue(at: 0, in: multiple.data[0]) == "app")
        #expect(multipleTable.facetValue(at: 1, in: multiple.data[0]) == "200")
        #expect(multipleTable.widgetHeadings == ["appName", "http.statusCode", "count"])
        #expect(multipleTable.widgetValues(for: multipleTable.rows[0]) == ["app", "200", "10"])
    }

    @Test func billboardsKeepMultiFacetLabels() throws {
        let result = try container(results: """
            [
              {"facet":["Checkout","200"],"count":10},
              {"facet":["Checkout","500"],"count":5},
              {"facet":["Payments","200"],"count":8}
            ]
            """)
        let chart = BillboardChart(config: ChartConfiguration(resultContainer: result))

        #expect(result.allFacets == ["Checkout, 200", "Checkout, 500", "Payments, 200"])
        #expect(chart.data.map(\.facet) == ["Checkout, 200", "Checkout, 500", "Payments, 200"])
    }

    @Test func comparisonShiftsPreviousPeriodForward() throws {
        let container = try container(results: """
        [
          {"beginTimeSeconds":1000,"endTimeSeconds":1060,"comparison":"current","count":1},
          {"beginTimeSeconds":400,"endTimeSeconds":460,"comparison":"previous","count":1}
        ]
        """)

        #expect(container.dateAdjustment == 600)
        #expect(container.adjustedTime(Date(timeIntervalSince1970: 400)) == Date(timeIntervalSince1970: 1000))
        #expect(container.comparisonDate(for: container.data[0]) == container.data[0].beginTime)
        #expect(container.comparisonDate(for: container.data[1]) == container.data[0].beginTime)
        #expect(container.data[1].beginTime == Date(timeIntervalSince1970: 400))
    }

    @Test func comparisonTablePairsTimeBucketsAndFacetsRatherThanResultOrder() throws {
        let container = try container(results: """
        [
          {"beginTimeSeconds":1000,"endTimeSeconds":1060,"facet":"a","comparison":"current","count":10},
          {"beginTimeSeconds":1000,"endTimeSeconds":1060,"facet":"b","comparison":"current","count":20},
          {"beginTimeSeconds":1060,"endTimeSeconds":1120,"facet":"a","comparison":"current","count":30},
          {"beginTimeSeconds":460,"endTimeSeconds":520,"facet":"a","comparison":"previous","count":3},
          {"beginTimeSeconds":400,"endTimeSeconds":460,"facet":"b","comparison":"previous","count":2},
          {"beginTimeSeconds":400,"endTimeSeconds":460,"facet":"a","comparison":"previous","count":1}
        ]
        """)
        let table = TableChart(config: ChartConfiguration(resultContainer: container))
        let rows = table.rows

        #expect(rows.count == 3)
        #expect(rows.map { $0.current?.numberFields["count"] } == [10, 20, 30])
        #expect(rows.map { $0.previous?.numberFields["count"] } == [1, 2, 3])
        #expect(rows.map { $0.datum.facet } == ["a", "b", "a"])
    }

    @Test func comparisonTableKeepsUnmatchedBucketsAndMissingFieldsBlank() throws {
        let container = try container(results: """
        [
          {"beginTimeSeconds":1000,"endTimeSeconds":1060,"comparison":"current","count":10},
          {"beginTimeSeconds":1060,"endTimeSeconds":1120,"comparison":"current","count":20},
          {"beginTimeSeconds":400,"endTimeSeconds":460,"comparison":"previous","other":1},
          {"beginTimeSeconds":520,"endTimeSeconds":580,"comparison":"previous","count":3},
          {"beginTimeSeconds":460,"endTimeSeconds":580,"comparison":"previous","count":4}
        ]
        """)
        let table = TableChart(config: ChartConfiguration(resultContainer: container))
        let rows = table.rows

        #expect(rows.count == 4)
        #expect(rows[0].previous?.numberFields["other"] == 1)
        #expect(table.value(for: "count", in: rows[0].previous) == "")
        #expect(rows[1].previous == nil)
        #expect(table.value(for: "count", in: rows[1].previous) == "")
        #expect(rows[2].current == nil)
        #expect(rows[2].previous?.numberFields["count"] == 3)
        // A different bucket width is not a match, even at the same aligned start.
        #expect(rows[3].current == nil)
        #expect(rows[3].previous?.numberFields["count"] == 4)
    }

    @Test func comparisonTableMatchesFullFacetTupleAndPreservesDuplicates() throws {
        let container = try container(results: """
        [
          {"facet":["app","200"],"comparison":"current","count":10},
          {"facet":["app","500"],"comparison":"current","count":20},
          {"facet":["app","200"],"comparison":"current","count":30},
          {"facet":["app","500"],"comparison":"previous","count":2},
          {"facet":["app","200"],"comparison":"previous","count":1},
          {"facet":["other","200"],"comparison":"previous","count":4}
        ]
        """)
        let rows = TableChart(config: ChartConfiguration(resultContainer: container)).rows

        #expect(rows.count == 4)
        #expect(rows.map { $0.current?.numberFields["count"] } == [10, 30, 20, nil])
        #expect(rows.map { $0.previous?.numberFields["count"] } == [1, nil, 2, 4])
        #expect(Set(rows.map(\.id)).count == rows.count)
    }

    @Test func comparisonTableHandlesAggregateAndSinglePeriodResults() throws {
        let aggregate = try container(results: """
        [{"comparison":"previous","count":1},{"comparison":"current","count":2}]
        """)
        let rows = TableChart(config: ChartConfiguration(resultContainer: aggregate)).rows
        #expect(rows.count == 1)
        #expect(rows[0].current?.numberFields["count"] == 2)
        #expect(rows[0].previous?.numberFields["count"] == 1)

        let previousOnly = try container(results: """
        [{"beginTimeSeconds":400,"endTimeSeconds":460,"comparison":"previous","count":1}]
        """)
        let previousRows = TableChart(config: ChartConfiguration(resultContainer: previousOnly)).rows
        #expect(previousRows.count == 1)
        #expect(previousRows[0].current == nil)
        #expect(previousOnly.comparisonDate(for: previousOnly.data[0]) == previousOnly.data[0].beginTime)
    }

    @Test func ordinaryTablesKeepSourceOrderAndDuplicateEventTimestamps() throws {
        let container = try container(results: """
        [{"timestamp":1000,"count":2},{"timestamp":1000,"count":1}]
        """)
        let rows = TableChart(config: ChartConfiguration(resultContainer: container)).rows

        #expect(rows.map { $0.current?.numberFields["count"] } == [2, 1])
        #expect(rows.allSatisfy { $0.previous == nil })
        #expect(Set(rows.map(\.id)).count == 2)
        #expect(container.comparisonDate(for: container.data[0]) == container.data[0].timestamp)
    }

    @Test func chartTypeFallsBackWhenResultsNoLongerSupportIt() throws {
        let single = try container(results: #"[{"count":5}]"#)
        let config = ChartConfiguration(resultContainer: single)
        #expect(config.chartType == .billboard)

        let timeseries = try container(results: #"[{"beginTimeSeconds":100,"endTimeSeconds":160,"count":1}]"#)
        config.updateResults(timeseries)
        #expect(config.chartType == .line)

        // a still-supported choice is kept
        config.chartType = .bar
        config.updateResults(timeseries)
        #expect(config.chartType == .bar)
    }

    @Test func switchesToTableForEventsAndNonNumericData() throws {
        let single = try container(results: #"[{"count":5}]"#)
        let config = ChartConfiguration(resultContainer: single)
        #expect(config.chartType == .billboard)

        let events = try container(results: #"[{"timestamp":1000,"appName":"A","duration":1.5}]"#)
        config.updateResults(events)
        #expect(config.chartType == .table)

        let strings = try container(results: #"[{"appName":"A"}]"#)
        #expect(ChartType.cases(for: strings) == [.table])
    }

    @Test func tableFormatterNormalizesEpochUnitsAndIntegers() throws {
        let seconds = try #require(TableValueFormatter.epochDate(1_700_000_000))
        let milliseconds = try #require(TableValueFormatter.epochDate(1_700_000_000_000))
        #expect(seconds == milliseconds)
        #expect(TableValueFormatter.epochDate(1_700_000_000_000_000_000_000) == nil)
        #expect(TableValueFormatter.numberDisplay(481016576) == "481016576")
        #expect(TableValueFormatter.numberDisplay(1.25) == "1.25")
    }

    @Test func resultExportConfigurationRoundTripsAndUsesRelativePaths() throws {
        let workbook = URL(fileURLWithPath: "/tmp/workbook/Queries.nrmd")
        let destination = URL(fileURLWithPath: "/tmp/workbook/reports/results.csv")
        #expect(ResultExporter.storedPath(destination, workbook: workbook) == "reports/results.csv")
        #expect(ResultExporter.storedPath(
            URL(fileURLWithPath: "/tmp/elsewhere/results.csv"), workbook: workbook
        ) == "/tmp/elsewhere/results.csv")

        let configuration = ResultExporter.Configuration(
            format: .csv, path: "reports/results.csv", update: true
        )
        let text = try ResultExporter.updating(configuration, in: "title: Example")
        #expect(try ResultExporter.configuration(in: text) == configuration)
        #expect(try ResultExporter.updating(nil, in: text) == "title: Example")
        #expect(configuration.destination(for: workbook) == destination)
    }

    @MainActor @Test func resultExportFormatsNRQLTablesAndLuaConsole() throws {
        let container = try container(results: """
            [{"beginTimeSeconds":1700000000,"endTimeSeconds":1700000060,"facet":"API","count":1.0,"label":"a,b"}]
            """)
        let query = NrqlQuery(from: "```nrql\nSELECT 1\n```")
        query.setState(.loaded(container))
        let csv = try #require(String(data: ResultExporter.data(for: query, format: .csv), encoding: .utf8))
        #expect(csv.contains("Timestamp,Facet"))
        #expect(csv.contains("API,1,\"a,b\""))
        #expect(csv.contains("1700000000000") == false)

        let lua = NrqlQuery(from: "```cell_config\nchart: console\n```\n```lua\nprint('done')\n```")
        lua.setState(.consoleLoaded, printedOutput: ["first", "second"])
        #expect(
            String(data: try ResultExporter.data(for: lua, format: .txt), encoding: .utf8)
                == "first\nsecond"
        )
        let json = try JSONDecoder().decode(
            JSONValue.self, from: ResultExporter.data(for: query, format: .json)
        )
        #expect(json["nrql"] != nil)
        #expect(json["rows"] != nil)
    }

    @MainActor @Test func resultExportOffersChartAndDataFormats() throws {
        let query = NrqlQuery(from: "```cell_config\nchart: line\n```\n```nrql\nSELECT count(*) TIMESERIES\n```")
        query.setState(.loaded(try container(results: """
            [
              {"beginTimeSeconds":1700000000,"endTimeSeconds":1700000060,"count":2},
              {"beginTimeSeconds":1700000060,"endTimeSeconds":1700000120,"count":3}
            ]
            """)))
        #expect(ResultExporter.formats(for: query) == [.png, .pdf, .csv, .tsv, .json])
        let png = try ResultExporter.data(for: query, format: .png)
        let pdf = try ResultExporter.data(for: query, format: .pdf)
        #expect(png.starts(with: Data([0x89, 0x50, 0x4E, 0x47])))
        #expect(String(data: pdf.prefix(5), encoding: .ascii) == "%PDF-")
    }

    @Test func tableCopyEscapesTSVAndCSV() {
        #expect(TableValueFormatter.tsv([["a\tb", "line\nbreak"]]) == "a b\tline break")
        #expect(TableValueFormatter.csv([["a,b", "say \"yes\""]]) == "\"a,b\",\"say \"\"yes\"\"\"")
    }

    @Test @MainActor func queryExposesRunStageAndStartTime() async throws {
        let query = NrqlQuery(
            from: "```sql\nSELECT count(*) FROM range(10000000)\n```",
            kind: .sql
        )
        query.run()
        await Task.yield()
        #expect(query.isRunning)
        #expect(query.runStartedAt != nil)
        #expect(!query.runStage.isEmpty)
        query.clearResults()
    }

    @Test func decodedResultKeepsFirstSeenFieldOrder() throws {
        let json = """
        {"nrql":"SELECT zeta, alpha, count, average FROM Transaction",
         "results":[{"zeta":"z","alpha":"a","count":1,"average":2.5}],
         "metadata":{"facets":null,"timeWindow":null}}
        """
        let container = try JSONDecoder().decode(NrdbResultContainer.self, from: Data(json.utf8))
        #expect(container.fieldNames == ["zeta", "alpha", "count", "average"])
    }

    @Test func facetedAttributeEchoedAsStringStillCharts() throws {
        let faceted = try container(results: """
        [{"beginTimeSeconds":100,"endTimeSeconds":160,"facet":"a","name":"a","count":1}]
        """)
        #expect(!faceted.prefersTable)
        #expect(ChartType.cases(for: faceted).contains(.line))

        let multi = try container(results: #"[{"facet":["a","b"],"name":"a","host":"b","count":1}]"#)
        #expect(!multi.prefersTable)

        let unrelated = try container(results: #"[{"facet":"a","name":"a","other":"x","count":1}]"#)
        #expect(unrelated.prefersTable)
    }

    @Test func formatParsesTypeAndAttributes() {
        let format = ChartFormat.parseMetadata("chart: Line\nattributes: smoothed, Points\nfuture: x")

        #expect(format.type == .line)
        #expect(format.attributes == ["smoothed", "points"])
        #expect(ChartFormat.parseMetadata("attributes: smoothed points,lines").attributes == ["smoothed", "points", "lines"])
        #expect(ChartFormat.parseMetadata("attributes:").attributes == [])
    }

    @MainActor @Test func automaticChartAvailabilityUpdatesWithEachResult() throws {
        let query = NrqlQuery(from: "```nrql\nSELECT count(*) TIMESERIES\n```")
        query.setState(.loaded(try container(results: """
            [
              {"beginTimeSeconds":1700000000,"endTimeSeconds":1700000060,"count":2},
              {"beginTimeSeconds":1700000060,"endTimeSeconds":1700000120,"count":3}
            ]
            """)))
        #expect(ChartAvailability(result: query, kind: .nrql).automaticType == .line)

        query.setState(.loaded(try container(results: #"[{"label":"only","count":1}]"#)))
        #expect(ChartAvailability(result: query, kind: .nrql).automaticType == .billboard)
    }

    @Test(arguments: ["", "auto", "AUTO", "0", "-1", "2.5", "nan", "infinity", "many", "999999999999999999999"])
    func automaticOrInvalidHeightDoesNotOverrideDefaults(value: String) throws {
        let config = ChartConfiguration(resultContainer: try container(results: #"[{"count":5}]"#))
        config.heightInLines = 40
        ChartFormat.parseMetadata("height: \(value)").apply(to: config)
        #expect(config.heightInLines == nil)
        #expect(config.documentHeight == nil)
        config.chartType = .bar
        #expect(config.documentHeight == 300)
    }

    @Test(arguments: [(300.0, 20), (307.0, 20), (308.0, 21), (293.0, 20), (292.0, 19), (0.0, 1), (-100.0, 1)])
    func resizingSnapsToWholeLinesAndKeepsAPositiveHeight(height: Double, lines: Int) {
        #expect(ChartConfiguration.lines(forHeight: height) == lines)
    }

    @MainActor @Test(arguments: [ChartType.billboard, .line, .bar, .pie, .plot, .table])
    func explicitChartHeightControlsRenderedLayout(type: ChartType) throws {
        let config = ChartConfiguration(resultContainer: try container(results: #"[{"count":5,"average":2}]"#))
        ChartFormat.parseMetadata(" Height: 32 ").apply(to: config)
        config.chartType = type
        let renderer = ImageRenderer(content: ConfigurableChartView(config: config)
            .withoutConfiguration().documentSized().frame(width: 700))
        var renderedSize = CGSize.zero
        renderer.render { size, _ in renderedSize = size }
        #expect(renderedSize == CGSize(width: 700, height: 480))
    }

    @MainActor @Test(arguments: [false, true])
    func billboardContentGrowsWithExplicitHeight(showGauge: Bool) throws {
        func image(lines: Int?) throws -> NSBitmapImageRep {
            let config = ChartConfiguration(resultContainer: try container(results: #"[{"facet":"App","count":50}]"#))
            config.heightInLines = lines
            config.billboard.showGauge = showGauge
            let renderer = ImageRenderer(content: ConfigurableChartView(config: config)
                .withoutConfiguration().documentSized().frame(width: 700).foregroundStyle(.white))
            return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        }
        func paintedPixels(_ image: NSBitmapImageRep) -> Int {
            var count = 0
            for y in 0..<image.pixelsHigh {
                for x in 0..<image.pixelsWide {
                    if (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 { count += 1 }
                }
            }
            return count
        }
        let automatic = try image(lines: nil)
        let small = try image(lines: 10)
        let large = try image(lines: 30)
        #expect(automatic.pixelsHigh < 300)
        #expect(small.pixelsHigh == 150)
        #expect(large.pixelsHigh == 450)
        #expect(paintedPixels(large) > paintedPixels(small) * 2)
    }

    @MainActor @Test(
        arguments: ["billboard"] + BillboardConfiguration.GaugeStyle.allCases.map(\.rawValue), [1, 2]
    )
    func automaticBillboardsCenterTilesAcrossAvailableWidth(style: String, count: Int) throws {
        let rows = (0..<count).map { #"{"facet":"App\#($0)","count":50}"# }.joined(separator: ",")
        let config = ChartConfiguration(resultContainer: try container(results: "[\(rows)]"))
        if let gaugeStyle = BillboardConfiguration.GaugeStyle(rawValue: style) {
            config.billboard.showGauge = true
            config.billboard.gaugeStyle = gaugeStyle
        }
        let renderer = ImageRenderer(content: ConfigurableChartView(config: config)
            .withoutConfiguration().documentSized().frame(width: 900).foregroundStyle(.white))
        let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        #expect(image.pixelsHigh < 300)
        let columnWidth = (900 - 32 - Double(count - 1) * 16) / Double(count)
        for index in 0..<count {
            let center = Int(16 + columnWidth / 2 + Double(index) * (columnWidth + 16))
            let hasCenteredContent = (center - 60..<center + 60).contains { x in
                (0..<image.pixelsHigh).contains { y in
                    (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1
                }
            }

            #expect(hasCenteredContent, "Tile \(index) should be centered in column \(index), not leave an empty column.")
        }
    }

    @MainActor @Test(arguments: ["billboard"] + BillboardConfiguration.GaugeStyle.allCases.map(\.rawValue))
    func shortBillboardsReflowFourTilesIntoOneRow(style: String) throws {
        let rows = (0..<4).map { #"{"facet":"App\#($0)","count":50}"# }.joined(separator: ",")
        let config = ChartConfiguration(resultContainer: try container(results: "[\(rows)]"))
        config.heightInLines = 8
        if let gaugeStyle = BillboardConfiguration.GaugeStyle(rawValue: style) {
            config.billboard.showGauge = true
            config.billboard.gaugeStyle = gaugeStyle
        }
        let renderer = ImageRenderer(content: ConfigurableChartView(config: config)
            .withoutConfiguration().documentSized().frame(width: 800).foregroundStyle(.white))
        let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        #expect(image.pixelsHigh == 120)
        for column in 0..<4 {
            let center = 106 + column * 196
            let hasTile = (center - 20..<center + 20).contains { x in
                (0..<image.pixelsHigh).contains { y in
                    (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1
                }
            }
            #expect(hasTile, "Short charts should use all four columns instead of wrapping after three tiles.")
        }
    }

    @MainActor @Test(arguments: ["billboard"] + BillboardConfiguration.GaugeStyle.allCases.map(\.rawValue))
    func widgetBillboardsUseAvailableHeightWithoutADocumentHeight(style: String) throws {
        func paintedHeight(height: CGFloat) throws -> Int {
            let config = ChartConfiguration(resultContainer: try container(results: #"[{"count":50}]"#))
            if let gaugeStyle = BillboardConfiguration.GaugeStyle(rawValue: style) {
                config.billboard.showGauge = true
                config.billboard.gaugeStyle = gaugeStyle
            }
            let renderer = ImageRenderer(content: ConfigurableChartView(config: config)
                .widgetSized().frame(width: 300, height: height).foregroundStyle(.white))
            let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            let paintedRows = (0..<image.pixelsHigh).filter { y in
                (0..<image.pixelsWide).contains { x in
                    (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2
                }
            }
            return (paintedRows.last ?? 0) - (paintedRows.first ?? 0)
        }
        let small = try paintedHeight(height: 100)
        let large = try paintedHeight(height: 240)
        #expect(small > 40)
        #expect(large > 120)
        #expect(large > small * 3 / 2)
    }

    @MainActor @Test(arguments: [BillboardConfiguration.GaugeStyle.linear, .linearCapacity])
    func widgetLinearGaugesRenderCapacityAndClampToTheirBounds(style: BillboardConfiguration.GaugeStyle) throws {
        func bluePixels(value: Double, maximum: Double = 100) throws -> Int {
            let config = ChartConfiguration(resultContainer: try container(results: "[{\"count\":\(value)}]"))
            config.billboard.showGauge = true
            config.billboard.gaugeStyle = style
            config.billboard.gaugeMax = maximum
            let renderer = ImageRenderer(content: ConfigurableChartView(config: config)
                .widgetSized().frame(width: 160, height: 110)
                .foregroundStyle(.white).accentColor(.blue))
            let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            var count = 0
            for y in 0..<image.pixelsHigh {
                for x in 0..<image.pixelsWide {
                    if let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                       color.alphaComponent > 0.5, color.blueComponent > color.redComponent + 0.3 {
                        count += 1
                    }
                }
            }
            return count
        }
        let half = try bluePixels(value: 50)
        #expect(half > 100)
        #expect(try bluePixels(value: 150) > half * 3 / 2)
        #expect(try bluePixels(value: -10) == 0)
        #expect(try bluePixels(value: 50, maximum: 0) == half)
    }

    @MainActor @Test(arguments: [110.0, 240.0])
    func widgetLinearGaugesKeepDistinctBarShapes(height: Double) throws {
        func paintedRows(style: BillboardConfiguration.GaugeStyle) throws -> Int {
            let config = ChartConfiguration(resultContainer: try container(results: #"[{"count":50}]"#))
            config.billboard.showGauge = true
            config.billboard.gaugeStyle = style
            let renderer = ImageRenderer(content: ConfigurableChartView(config: config)
                .widgetSized().frame(width: 160, height: height)
                .foregroundStyle(.white).accentColor(.blue))
            let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            return (0..<image.pixelsHigh).filter { y in
                (0..<image.pixelsWide).contains { x in
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                    return color.alphaComponent > 0.5 && color.blueComponent > color.redComponent + 0.3
                }
            }.count
        }
        let linear = try paintedRows(style: .linear)
        let capacity = try paintedRows(style: .linearCapacity)
        #expect(capacity > 0)
        #expect(linear > capacity * 3 / 2, "Linear should use a substantial bar rather than the thin capacity capsule.")
    }

    @MainActor @Test func widgetTablesRenderHeadersAndRowsWithoutPlatformControls() throws {
        let result = try container(results: #"[{"Service":"API","Count":48},{"Service":"Web","Count":32}]"#)
        let config = ChartConfiguration(resultContainer: result)
        config.chartType = .table
        let renderer = ImageRenderer(content: ConfigurableChartView(config: config)
            .widgetSized().frame(width: 320, height: 96).foregroundStyle(.white))
        let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        for row in 0..<3 {
            let hasText = (row * 22 + 3..<row * 22 + 19).contains { y in
                (0..<image.pixelsWide).contains { x in
                    (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2
                }
            }
            #expect(hasText, "The widget should draw its header and each data row, not a platform Table placeholder.")
        }
    }

    @MainActor @Test func widgetSizeHidesAxesAndLegendsToExpandThePlot() throws {
        let result = try container(results: """
            [
              {"beginTimeSeconds":1000,"endTimeSeconds":1060,"count":10,"average":5},
              {"beginTimeSeconds":1060,"endTimeSeconds":1120,"count":20,"average":8}
            ]
            """)
        func plotFrame(for family: WidgetFamily) throws -> CGRect {
            let config = ChartConfiguration(resultContainer: result)
            var frames: [CGRect] = []
            let renderer = ImageRenderer(content: ConfigurableChartView(config: config)
                .widgetSized(for: family)
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        if let frame = proxy.plotFrame {
                            let _ = frames.append(geometry[frame])
                        }
                        Color.clear
                    }
                }
                .frame(width: 320, height: 180))
            _ = try #require(renderer.cgImage)
            return try #require(frames.last)
        }
        let small = try plotFrame(for: .systemSmall)
        let medium = try plotFrame(for: .systemMedium)
        let large = try plotFrame(for: .systemLarge)
        #expect(medium.width > large.width + 10)
        #expect(small.height > medium.height + 8)
        #expect(abs(small.width - medium.width) < 1)
    }

    @Test func formatAppliesToTimeseriesConfig() throws {
        let timeseries = try container(results: #"[{"beginTimeSeconds":100,"endTimeSeconds":160,"count":1}]"#)

        // no attributes: defaults stay, type is applied
        var config = ChartConfiguration(resultContainer: timeseries)
        ChartFormat.parseMetadata("chart: bar").apply(to: config)
        #expect(config.chartType == .bar)

        // listed attributes are on, the rest off
        config = ChartConfiguration(resultContainer: timeseries)
        ChartFormat.parseMetadata("chart: line\nattributes: points").apply(to: config)
        #expect(config.timeseries.showDataPoints)
        #expect(!config.timeseries.isSmoothed)
        #expect(!config.timeseries.showLines)

        // neither lines nor points would be invisible
        config = ChartConfiguration(resultContainer: timeseries)
        ChartFormat.parseMetadata("chart: line\nattributes: smoothed").apply(to: config)
        #expect(config.timeseries.showLines)
        #expect(!config.timeseries.showDataPoints)

        // a type the data can't show is ignored
        config = ChartConfiguration(resultContainer: timeseries)
        ChartFormat.parseMetadata("chart: pie").apply(to: config)
        #expect(config.chartType == .line)
    }

    @Test func parameterizedAttributesApplyAndPreserveFieldNames() throws {
        let result = try container(results: #"[{"Count":5,"Response Time":2,"size":3}]"#)
        let config = ChartConfiguration(resultContainer: result)
        let gauge = ChartFormat.parseMetadata("chart: billboard\nattributes: gauge, max(250), style(circularCapacity)")
        gauge.apply(to: config)
        #expect(config.billboard.showGauge)
        #expect(config.billboard.gaugeMax == 250)
        #expect(config.billboard.gaugeStyle == .circularCapacity)
        ChartFormat.parseMetadata("chart: billboard\nattributes: gauge, max(-1)").apply(to: config)
        #expect(config.billboard.gaugeMax == 250)

        ChartFormat.parseMetadata(
            "chart: plot\nattributes: x(Response Time), y(Count), size(), color(), x-log"
        ).apply(to: config)
        #expect(config.plot.xField == "Response Time")
        #expect(config.plot.yField == "Count")
        #expect(config.plot.xLogScale)
        #expect(!config.plot.colorFacets)
        #expect(config.plot.sizeField == nil && config.plot.colorField == nil)
    }

    @Test func billboardAndScatterRespectFacetChangesIncludingAllOff() throws {
        let result = try container(results: """
            [{"facet":"A","Count":1,"Other":3},{"facet":"B","Count":2,"Other":4}]
            """)
        let config = ChartConfiguration(resultContainer: result)
        let billboard = BillboardChart(config: config)
        let scatter = ScatterPlot(config: config)
        config.facets.all[0].isSelected = false
        #expect(Set(billboard.data.compactMap(\.facet)) == ["B"])
        #expect(scatter.filteredData.map(\.facet) == ["B"])
        config.facets.all[1].isSelected = false
        #expect(billboard.data.isEmpty)
        #expect(scatter.filteredData.isEmpty)
        config.facets.all[0].isSelected = true
        config.plot.xField = "Other"
        #expect(scatter.filteredData.first?.x == 3)
    }

    @Test func keysetParsesPerRowAndGroupedShapes() throws {
        let rows = try container(results: #"[{"key":"duration","type":"numeric"},{"key":"name","type":"string"}]"#)
        let fromRows = Attribute.attributes(event: "Transaction", fromKeyset: rows)
        #expect(fromRows.map(\.key) == ["duration", "name"])
        #expect(fromRows.first?.type == "numeric")

        let grouped = try container(results: #"[{"stringKeys":["name"],"numericKeys":["duration","error"],"booleanKeys":["error"],"allKeys":["duration","error","name"]}]"#)
        let fromGroups = Attribute.attributes(event: "Transaction", fromKeyset: grouped)
        #expect(fromGroups.map(\.key) == ["duration", "error", "name"])
        #expect(fromGroups.map(\.type) == ["numeric", "boolean", "string"])
    }
}
