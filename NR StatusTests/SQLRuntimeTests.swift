import Foundation
import LuaSwift
import Testing
@testable import NR_Status

@Suite(.serialized)
struct SQLRuntimeTests {
    @Test func reportsDuckDBBinderMessageForInvalidColumns() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "timestamp,value\n2026-01-01,1\n".write(
            to: folder.appendingPathComponent("table.csv"), atomically: true, encoding: .utf8
        )
        do {
            _ = try SQLRuntime.run(
                "SELECT duration FROM 'table.csv'",
                results: [],
                config: NrqlConnection(),
                workingDirectory: folder,
                timeout: 30
            )
            Issue.record("Expected an invalid column error")
        } catch {
            let message = error.localizedDescription
            #expect(message.contains("duration"))
            #expect(message.contains("Candidate bindings"))
            #expect(!message.contains("DuckDBDatabaseError error 6"))
        }

    }

    @Test func timeAndNumericSQLResultOffersLineChartFirst() throws {
        let value = JSONValue.object([
            "rows": .array([
                .object([
                    "timestamp": .number(1_700_000_000),
                    "duration": .number(0.5),
                ]),
            ]),
            "facets": .array([]),
        ])
        let result = SQLResult(value: value)
        let container = result.resultContainer()
        #expect(!result.shouldDefaultToTable)
        #expect(ChartType.cases(for: container).first == .line)
    }

    @Test func denseEventSQLResultsDefaultToTable() throws {
        let rows = (0..<1_001).map { index in
            JSONValue.object([
                "timestamp": .number(Decimal(1_700_000_000 + index)),
                "duration": .number(0.5),
            ])
        }
        let result = SQLResult(value: .object(["rows": .array(rows), "facets": .array([])]))
        #expect(result.shouldDefaultToTable)
        #expect(result.resultContainer().prefersTable)
        #expect(!ChartType.cases(for: result.resultContainer()).contains(.line))
    }

    @Test @MainActor func largeSQLTimeSeriesHidesLineButExplainsWhy() throws {
        let rows = (0..<1_001).map { index in
            JSONValue.object([
                "timestamp": .number(Decimal(1_700_000_000 + index)),
                "duration": .number(0.5),
            ])
        }
        let result = SQLResult(value: .object(["rows": .array(rows), "facets": .array([])]))
        let query = NrqlQuery(from: "```sql\nSELECT 1\n```", kind: .sql)
        query.setState(.sqlLoaded(result))
        let availability = ChartAvailability(result: query, kind: .sql)
        #expect(!availability.availableTypes.contains(.line))
        #expect(availability.explanation(for: .line)?.contains("1,000") == true)
    }

    @Test @MainActor func quickChartAvailabilityUsesSQLColumnShape() throws {
        let result = SQLResult(value: .object([
            "rows": .array([
                .object([
                    "timestamp": .number(1_700_000_000),
                    "duration": .number(0.5),
                    "size": .number(4),
                ]),
            ]),
            "facets": .array([]),
        ]))
        let query = NrqlQuery(from: "```sql\nSELECT 1\n```", kind: .sql)
        query.setState(.sqlLoaded(result))
        let availability = ChartAvailability(result: query, kind: .sql)
        #expect(availability.availableTypes.contains(.table))
        #expect(availability.availableTypes.contains(.line))
        #expect(availability.availableTypes.contains(.plot))
        #expect(availability.explanation(for: .line) == nil)
    }

    @Test @MainActor func quickChartAvailabilityReportsMissingNumericFields() throws {
        let result = SQLResult(value: .object([
            "rows": .array([.object(["timestamp": .string("2026-01-01")])]),
            "facets": .array([]),
        ]))
        let query = NrqlQuery(from: "```sql\nSELECT 1\n```", kind: .sql)
        query.setState(.sqlLoaded(result))
        let availability = ChartAvailability(result: query, kind: .sql)
        #expect(availability.availableTypes == [.table])
        #expect(availability.explanation(for: .line)?.contains("numeric") == true)
        #expect(availability.availableModes.contains(.json))
        #expect(availability.availableModes.contains(.hidden))
    }

    @Test @MainActor func rawNRQLEventsOnlyOfferTable() throws {
        let query = NrqlQuery(from: "```nrql\nFROM Transaction SELECT *\n```", kind: .nrql)
        let container = try JSONDecoder().decode(NrdbResultContainer.self, from: Data("""
        {
          "nrql": "FROM Transaction SELECT *",
          "results": [{
            "timestamp": 1700000000,
            "appId": 1,
            "duration": 0.5,
            "name": "Controller/index"
          }],
          "metadata": {"timeWindow": null, "facets": null}
        }
        """.utf8))
        query.setState(.loaded(container))
        let availability = ChartAvailability(result: query, kind: .nrql)
        #expect(availability.availableTypes == [.table])
        #expect(availability.explanation(for: .line) != nil)
    }

    @Test func sqlFenceRoundTrips() throws {
        let source = NrqlCellKind.sql.wrap("SELECT 1")
        #expect(NrqlCellKind.detect(in: source) == .sql)
        #expect(NrqlCellKind.sql.unwrap(source) == "SELECT 1")
        let cell = NrqlCell(text: source)
        #expect(cell.isRunnable)
        #expect(cell.query.kind == .sql)
    }

    @Test func bindsWorkbookValues() throws {
        let config = try NrqlConnection.parseDocumentConfig("""
            bindings:
              - name: answer
                expression: 42
              - name: label
                value: "O'Reilly"
            """)
        let result = try SQLRuntime.run(
            "SELECT {{ config.answer }} AS answer, {{ config.label }} AS label",
            results: [], config: config, workingDirectory: nil, timeout: 30
        )
        let container = try SQLRuntime.container(from: result)
        #expect(container.data.first?.numberFields["answer"] == 42)
        #expect(container.data.first?.stringFields["label"] == "O'Reilly")
    }

    @Test func registersNamedUpstreamResult() throws {
        let health = LuaValue.table([
            "rows": .array([
                .table(["service": .string("api"), "count": .number(3)]),
                .table(["service": .string("worker"), "count": .number(1)]),
            ])
        ])
        let result = try SQLRuntime.run(
            "SELECT service, count * 2 AS doubled FROM health ORDER BY count DESC",
            results: [.init(name: "health", value: health)],
            config: NrqlConnection(), workingDirectory: nil, timeout: 30
        )
        let container = try SQLRuntime.container(from: result)
        #expect(container.data.count == 2)
        #expect(container.data.first?.numberFields["doubled"] == 6)
    }

    @Test func mapsConfiguredTimeAndFacetColumns() throws {
        let result = try SQLRuntime.run(
            "SELECT TIMESTAMP '2025-01-02 03:04:05' AS observed_at, 'api' AS service, 3 AS requests",
            results: [], config: NrqlConnection(),
            mapping: .init(configuration: "x: observed_at\nfacet: service"),
            workingDirectory: nil, timeout: 30
        )
        let row = try SQLRuntime.container(from: result).data.first
        #expect(row?.timestamp != nil)
        #expect(row?.facet == "api")
    }

    @Test func wideSQLResultsDefaultToTable() throws {
        let fields = (1...12).map { "\"column_\($0)\"" }
        let result = try SQLRuntime.run(
            "SELECT \(fields.map { "1 AS \($0)" }.joined(separator: ", "))",
            results: [], config: NrqlConnection(), workingDirectory: nil, timeout: 30
        )
        let container = try SQLRuntime.container(from: result)
        #expect(container.prefersTable)
        #expect(ChartType.cases(for: container) == [.table])
    }

    @Test func ordersDirectTableReferencesAsDependencies() {
        let upstream = NrqlCell(text: """
            ```cell_config
            var: health
            ```
            ```lua
            return { rows = {} }
            ```
            """)
        let query = NrqlCell(text: "```sql\nSELECT * FROM health\n```")
        #expect(upstream.query.resultNames == ["health"])
        #expect(query.query.nrql.contains("health"))
        #expect(NrqlDependencies.dependencies(of: query, in: [upstream, query]).map(\.id) == [upstream.id])
        let commented = NrqlCell(text: "```sql\n-- FROM health\nSELECT 1\n```")
        #expect(NrqlDependencies.dependencies(of: commented, in: [upstream, commented]).isEmpty)
    }

    @Test func writesInsideWorkbookFolder() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        _ = try SQLRuntime.run(
            "COPY (SELECT 7 AS value) TO 'result.csv' (HEADER, DELIMITER ',')",
            results: [], config: NrqlConnection(), workingDirectory: folder, timeout: 30
        )
        #expect(try String(contentsOf: folder.appendingPathComponent("result.csv"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines) == "value\n7")
    }

    @Test func writesDotSlashFileInsideWorkbookFolder() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        _ = try SQLRuntime.run(
            "COPY (SELECT 7 AS value) TO './impersonated_paths.csv' (FORMAT CSV, HEADER)",
            results: [], config: NrqlConnection(), workingDirectory: folder, timeout: 30
        )
        #expect(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("impersonated_paths.csv").path
        ))
    }

    @Test func slashStringLiteralIsNotTreatedAsAFilePath() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        _ = try SQLRuntime.run(
            """
            COPY (
              SELECT replace('/api/users', '/', '_') AS normalized
            ) TO './impersonated_paths.csv' (FORMAT CSV, HEADER)
            """,
            results: [], config: NrqlConnection(), workingDirectory: folder, timeout: 30
        )
        let output = try String(
            contentsOf: folder.appendingPathComponent("impersonated_paths.csv"), encoding: .utf8
        )
        #expect(output.contains("_api_users"))
    }

    @Test func runsMultipleStatementsAndReadsSiblingFile() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "value\n7\n".write(
            to: folder.appendingPathComponent("input.csv"), atomically: true, encoding: .utf8
        )
        let result = try SQLRuntime.run(
            "CREATE TEMP TABLE doubled AS SELECT value * 2 AS value FROM read_csv('input.csv'); SELECT * FROM doubled",
            results: [], config: NrqlConnection(), workingDirectory: folder, timeout: 30
        )
        #expect(try SQLRuntime.container(from: result).data.first?.numberFields["value"] == 14)
    }

    @Test func readsSiblingFileUsingReplacementScanSyntax() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "name,value\napi,7\n".write(
            to: folder.appendingPathComponent("table.csv"), atomically: true, encoding: .utf8
        )
        let result = try SQLRuntime.run(
            "SELECT * FROM 'table.csv'",
            results: [], config: NrqlConnection(), workingDirectory: folder, timeout: 30
        )
        #expect(try SQLRuntime.container(from: result).data.first?.numberFields["value"] == 7)
    }

    @Test func readsFiveThousandWideRowsWithinDefaultTimeout() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let headers = (1...30).map { "column_\($0)" }.joined(separator: ",")
        let wide = (1...30).map { "field_\($0)_" + String(repeating: "x", count: 12) }.joined(separator: ",")
        try ([headers] + Array(repeating: wide, count: 5_000)).joined(separator: "\n")
            .write(to: folder.appendingPathComponent("table.csv"), atomically: true, encoding: .utf8)
        let result = try await SQLRuntime.runAsync(
            "SELECT * FROM 'table.csv'",
            results: [], config: NrqlConnection(), workingDirectory: folder,
            timeout: SQLRuntime.defaultTimeout
        )
        #expect(try SQLRuntime.container(from: result).data.count == 5_000)
    }

    @Test func independentConnectionsCanRunConcurrently() async throws {
        async let left = SQLRuntime.runAsync(
            "SELECT 1 AS value", results: [], config: NrqlConnection(),
            workingDirectory: nil, timeout: 30
        )
        async let right = SQLRuntime.runAsync(
            "SELECT 2 AS value", results: [], config: NrqlConnection(),
            workingDirectory: nil, timeout: 30
        )
        let leftValue = try await SQLRuntime.container(from: left)
        let rightValue = try await SQLRuntime.container(from: right)
        #expect(leftValue.data.first?.numberFields["value"] == 1)
        #expect(rightValue.data.first?.numberFields["value"] == 2)
    }

    @Test func limitTenIsIndependentOfCSVResultVolume() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let headers = (1...30).map { "column_\($0)" }.joined(separator: ",")
        let row = (1...30).map { "field_\($0)_" + String(repeating: "x", count: 40) }.joined(separator: ",")
        try ([headers] + Array(repeating: row, count: 5_000)).joined(separator: "\n")
            .write(to: folder.appendingPathComponent("table.csv"), atomically: true, encoding: .utf8)

        let result = try await SQLRuntime.runAsync(
            "SELECT * FROM 'table.csv' LIMIT 10",
            results: [], config: NrqlConnection(), workingDirectory: folder, timeout: 30
        )
        #expect(try SQLRuntime.container(from: result).data.count == 10)
    }

    @Test func textOnlyTwoColumnCSVStaysTabularAndFast() async throws {
        let workbookFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workbookFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workbookFolder) }
        try (["Timestamp,App Name"] + Array(repeating: "\"December 09, 2026 0:13:26\",TaT API", count: 5_000))
            .joined(separator: "\n")
            .write(to: workbookFolder.appendingPathComponent("table.csv"), atomically: true, encoding: .utf8)
        let clock = ContinuousClock()
        let queryStarted = clock.now
        let result = try await SQLRuntime.runAsync(
            "SELECT Timestamp, \"App Name\" FROM 'table.csv'",
            results: [], config: NrqlConnection(), workingDirectory: workbookFolder,
            timeout: SQLRuntime.defaultTimeout
        )
        let queryFinished = clock.now
        let container = try SQLRuntime.container(from: result)
        #expect(container.data.count == 5_000)
        #expect(queryStarted.duration(to: queryFinished) < .seconds(5))
        #expect(container.prefersTable)
    }

    @Test @MainActor func timestampAndDurationSQLAllowsLineChart() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try (
            ["Timestamp,Duration"] +
            (0..<100).map { index in
                String(format: "2026-12-09T00:%02d:00Z,0.1", index % 60)
            }
        ).joined(separator: "\n").write(
            to: folder.appendingPathComponent("table.csv"), atomically: true, encoding: .utf8
        )
        let result = try await SQLRuntime.runAsync(
            "SELECT timestamp, duration FROM 'table.csv' LIMIT 100",
            results: [], config: NrqlConnection(), workingDirectory: folder, timeout: 30
        )
        let native = SQLResult(value: result)
        let rawTimestamp = native.value(row: 0, column: native.columnNames.firstIndex(of: "Timestamp")!)
        #expect(rawTimestamp != nil, "Raw timestamp: \(String(describing: rawTimestamp))")
        if case .string(let text) = rawTimestamp {
            #expect(TableValueFormatter.parseDate(text) != nil, "Unparsed timestamp: \(text)")
        }
        #expect(native.hasTimeColumn)
        #expect(native.numericColumnNames.contains("Duration"))
        #expect(ChartType.cases(for: native.chartShape).contains(.line))

        let query = NrqlQuery(from: "```sql\nSELECT timestamp, duration FROM 'table.csv' LIMIT 100\n```", kind: .sql)
        query.setState(.sqlLoaded(native))
        let availability = ChartAvailability(result: query, kind: .sql)
        #expect(availability.availableModes.contains(.chart(.line)))
        var cell = NrqlCell(text: "```sql\nSELECT timestamp, duration FROM 'table.csv' LIMIT 100\n```")
        cell.configurationText = "chart: line"
        cell.query.text = cell.text
        #expect(cell.query.format?.type == .line)
        cell.query.setState(.sqlLoaded(native))
        #expect(
            ChartAvailability(result: cell.query, kind: .sql).availableTypes.contains(
                cell.query.format?.type ?? .table
            )
        )
        let converted = try #require(cell.query.resultContainer)
        #expect(converted.isSQL)
        #expect(converted.isEvents)
        #expect(converted.numberFieldNames.contains("Duration"))
        #expect(converted.chartShape.rowCount == 100)
        #expect(converted.chartShape.fieldCount <= 8)
        #expect(converted.chartShape.isSQL)
        #expect(converted.chartShape.isEvents)
        #expect(converted.chartShape.numberFieldCount == 1)
        #expect(ChartType.cases(for: converted.chartShape).contains(.line))
    }

    @Test func parsesNewRelicCSVDateFormat() throws {
        let date = TableValueFormatter.parseDate("December 09, 2026 0:13:26")
        #expect(date != nil)
        #expect(TableValueFormatter.dateCopy(try #require(date)).hasPrefix("2026-12-09T00:13:26"))
    }

    @Test func sqlComparatorSortsTimestampValues() throws {
        let result = SQLResult(value: .object([
            "columns": .array([.string("Timestamp")]),
            "rows": .array([
                .object(["Timestamp": .string("2026-12-09T00:02:00Z")]),
                .object(["Timestamp": .string("2026-12-09T00:01:00Z")]),
            ]),
        ]))
        #expect(result.display(row: 0, column: 0) > result.display(row: 1, column: 0))
    }

    @Test func SQLCellKeepsNativeTableResultUntilChartIsRequested() async throws {
        let query = NrqlQuery(from: "```sql\nSELECT 1 AS value\n```", kind: .sql)
        await query.getData(workingDirectory: nil)
        if case .sqlLoaded(let result) = query.state {
            #expect(result.columnNames == ["value"])
            #expect(result.rowCount == 1)
        } else {
            Issue.record("SQL query did not preserve its native table result")
        }

    }

    @Test func sqlResultKeepsProjectionOrder() async throws {
        let result = try await SQLRuntime.runAsync(
            "SELECT 3 AS zeta, 'a' AS alpha, 1 AS count",
            results: [], config: NrqlConnection(), workingDirectory: nil, timeout: 30
        )
        #expect(SQLResult(value: result).columnNames == ["zeta", "alpha", "count"])
    }

    @Test func sqlRuntimeReportsExecutionAndMaterializationPhases() async throws {
        final class Phases: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [SQLRuntime.Phase] = []
            func append(_ phase: SQLRuntime.Phase) { lock.withLock { values.append(phase) } }
            func all() -> [SQLRuntime.Phase] { lock.withLock { values } }
        }
        let phases = Phases()
        _ = try await SQLRuntime.runAsync(
            "SELECT * FROM range(10)",
            results: [], config: NrqlConnection(), workingDirectory: nil, timeout: 30,
            onPhase: { phase in phases.append(phase) }
        )
        let labels = phases.all().map(\.label)
        #expect(labels.contains("Preparing DuckDB"))
        #expect(labels.contains("Executing DuckDB SQL"))
        #expect(labels.contains("Reading DuckDB results"))
        #expect(labels.contains("Preparing SQL result table"))
    }

    @Test func sqlTableSortsAndCopiesHundredLargeNumericRows() {
        let values = (0..<100).reversed().map {
            JSONValue.object([
                "timestamp": .number(Decimal(1_700_000_000_000) + Decimal($0)),
                "value": .number(Decimal($0)),
            ])
        }
        let result = SQLResult(value: .object([
            "columns": .array([.string("timestamp"), .string("value")]),
            "rows": .array(values),
        ]))
        #expect(result.sortedRowIndices(by: 0, ascending: true).first == 99)
        #expect(result.sortedRowIndices(by: 0, ascending: false).first == 0)
        let copied = result.copyRows(Array(result.sortedRowIndices(by: 0, ascending: true).prefix(2)))
        #expect(copied.split(separator: "\n").count == 3)
        #expect(copied.contains("timestamp\tvalue"))
    }

    @Test func rejectsFilesOutsideWorkbookFolder() throws {
        let folder = FileManager.default.temporaryDirectory
        #expect(throws: (any Error).self) {
            _ = try SQLRuntime.run(
                "COPY (SELECT 1) TO '../escaped.csv'",
                results: [], config: NrqlConnection(), workingDirectory: folder, timeout: 30
            )
        }
    }

    @Test func rejectsSymlinksOutsideWorkbookFolder() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let outside = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try "secret".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("linked.csv"), withDestinationURL: outside
        )
        #expect(throws: (any Error).self) {
            _ = try SQLRuntime.run(
                "SELECT * FROM read_csv('linked.csv')",
                results: [], config: NrqlConnection(), workingDirectory: folder, timeout: 30
            )
        }
    }

    @Test func confinesBoundFileParameters() throws {
        let config = try NrqlConnection.parseDocumentConfig("""
            bindings:
              - name: file
                value: "/etc/passwd"
            """)
        #expect(throws: (any Error).self) {
            _ = try SQLRuntime.run(
                "SELECT * FROM read_csv({{ config.file }})",
                results: [], config: config,
                workingDirectory: FileManager.default.temporaryDirectory, timeout: 30
            )
        }
    }
}
