import Foundation
import LuaSwift
import Testing
@testable import NR_Status

struct SQLRuntimeTests {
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
        #expect(result.tableValue?["rows"]?.arrayValue?.first?.tableValue?["answer"]?.intValue == 42)
        #expect(result.tableValue?["rows"]?.arrayValue?.first?.tableValue?["label"]?.stringValue == "O'Reilly")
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
        #expect(result.tableValue?["rows"]?.arrayValue?.count == 2)
        #expect(result.tableValue?["rows"]?.arrayValue?.first?.tableValue?["doubled"]?.intValue == 6)
    }

    @Test func mapsConfiguredTimeAndFacetColumns() throws {
        let result = try SQLRuntime.run(
            "SELECT TIMESTAMP '2025-01-02 03:04:05' AS observed_at, 'api' AS service, 3 AS requests",
            results: [], config: NrqlConnection(),
            mapping: .init(configuration: "x: observed_at\nfacet: service"),
            workingDirectory: nil, timeout: 30
        )
        let row = result.tableValue?["rows"]?.arrayValue?.first?.tableValue
        #expect(row?["timestamp"]?.numberValue != nil)
        #expect(row?["facet"]?.stringValue == "api")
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
        #expect(result.tableValue?["rows"]?.arrayValue?.first?.tableValue?["value"]?.intValue == 14)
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
