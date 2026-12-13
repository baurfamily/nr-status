import Foundation
import Testing
@testable import NR_Status

@Suite(.serialized)
struct WorkbookResultCacheTests {
    private let enabledKey = WorkbookResultCache.Settings.enabledKey
    private let dedicatedKey = WorkbookResultCache.Settings.dedicatedLocationKey
    private let directoryKey = WorkbookResultCache.Settings.directoryKey
    private let registryKey = WorkbookResultCache.Settings.registryKey

    @Test func siblingCachePathUsesHiddenWorkbookStem() {
        let workbook = URL(fileURLWithPath: "/tmp/Examples/My Workbook.nrmd")
        #expect(
            WorkbookResultCache.cacheDirectory(for: workbook)?.lastPathComponent
                == ".My Workbook.cache"
        )
    }

    @Test func sourceHashIsStableAcrossDocumentRoundTrip() throws {
        let source = """
        ```cell_config
        chart: line
        title: Example
        ```
        ```sql
        SELECT timestamp, duration FROM './table.csv' LIMIT 100
        ```
        """
        let before = NRQL_EditorDocument(text: source)
        let reopened = NRQL_EditorDocument(text: before.text)
        let first = try #require(before.cells.first)
        let second = try #require(reopened.cells.first)
        #expect(WorkbookResultCache.sourceHash(first) == WorkbookResultCache.sourceHash(second))
    }

    @Test func dedicatedCachePathIsNamespacedByWorkbookPath() throws {
        let old = WorkbookResultCache.Settings.defaults.object(forKey: dedicatedKey)
        let oldDirectory = WorkbookResultCache.Settings.defaults.object(forKey: directoryKey)
        defer {
            restore(old, key: dedicatedKey)
            restore(oldDirectory, key: directoryKey)
        }
        WorkbookResultCache.Settings.defaults.set(true, forKey: dedicatedKey)
        WorkbookResultCache.Settings.defaults.set("/tmp/cache-root", forKey: directoryKey)
        let one = try #require(WorkbookResultCache.cacheDirectory(
            for: URL(fileURLWithPath: "/tmp/one/Workbook.nrmd")
        ))
        let two = try #require(WorkbookResultCache.cacheDirectory(
            for: URL(fileURLWithPath: "/tmp/two/Workbook.nrmd")
        ))
        #expect(one.deletingLastPathComponent().path == "/tmp/cache-root")
        #expect(one.lastPathComponent.hasPrefix("Workbook."))
        #expect(one != two)
    }

    @Test @MainActor func documentRunWritesCacheAndReopenRestoresIt() async throws {
        try await withTemporarySettings(enabled: true) { _, workbook in
            var document = NRQL_EditorDocument(
                text: "```lua\nreturn { rows = { { count = 3 } } }\n```"
            )
            document.useSourceURL(workbook)
            await document.runAllQueries().value
            let directory = try #require(WorkbookResultCache.cacheDirectory(for: workbook))
            #expect(FileManager.default.fileExists(atPath: directory.path))

            let reopened = NRQL_EditorDocument(text: document.text)
            reopened.useSourceURL(workbook)
            for _ in 0..<100 where !reopened.cells[0].query.resultIsCached {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(reopened.cells[0].query.resultIsCached)
            #expect(reopened.cells[0].query.resultContainer?.data.first?.numberFields["count"] == 3)
        }
    }

    @Test func disabledCacheDoesNotWriteOrRestore() async throws {
        try await withTemporarySettings(enabled: false) { _, workbook in
            let cell = NrqlCell(text: "```lua\nreturn { rows = { { count = 1 } } }\n```")
            await cell.query.getData()
            let entry = try #require(WorkbookResultCache.snapshot(for: cell, ordinal: 1))
            try WorkbookResultCache.store(entry, workbook: workbook)
            let directory = try #require(WorkbookResultCache.cacheDirectory(for: workbook))
            #expect(!FileManager.default.fileExists(atPath: directory.path))
            #expect(WorkbookResultCache.entries(
                for: [.init(ordinal: 1, sourceHash: WorkbookResultCache.sourceHash(cell))],
                workbook: workbook
            ).isEmpty)
        }
    }

    @Test @MainActor func tabularResultRestoresAsCached() async throws {
        try await withTemporarySettings(enabled: true) { _, workbook in
            let cell = NrqlCell(text: "```lua\nreturn { rows = { { count = 7 } } }\n```")
            await cell.query.getData()
            let entry = try #require(WorkbookResultCache.snapshot(for: cell, ordinal: 1))
            try WorkbookResultCache.store(entry, workbook: workbook)

            let entries = WorkbookResultCache.entries(
                for: [.init(ordinal: 1, sourceHash: WorkbookResultCache.sourceHash(cell))],
                workbook: workbook
            )
            let restored = NrqlQuery(from: cell.text, kind: .lua)
            try WorkbookResultCache.restore(try #require(entries[1]), into: restored)
            #expect(restored.resultIsCached)
            #expect(restored.resultContainer?.data.first?.numberFields["count"] == 7)
        }
    }

    @Test @MainActor func restoredConfigSnapshotTracksLaterBindingChanges() async throws {
        try await withTemporarySettings(enabled: true) { _, workbook in
            var document = NRQL_EditorDocument(text: """
                ---
                bindings:
                  - name: limit
                    value: 10
                    type: number
                ---

                ```lua
                return { rows = { { limit = config.limit } } }
                ```
                """)
            document.useSourceURL(workbook)
            await document.runAllQueries().value

            let reopened = NRQL_EditorDocument(text: document.text)
            let profiles = try NerdgraphProfiles.shared.load()
            let entry = try #require(WorkbookResultCache.entries(
                for: reopened.cells.enumerated().map {
                    .init(ordinal: $0.offset, sourceHash: WorkbookResultCache.sourceHash($0.element))
                },
                workbook: workbook
            )[1])
            try WorkbookResultCache.restore(entry, into: reopened.cells[1].query)
            #expect(reopened.staleCellIds(profiles: profiles).isEmpty)

            var updated = reopened
            try updated.setDocumentBinding(name: "limit", value: "20")
            #expect(updated.staleCellIds(profiles: profiles) == [updated.cells[1].id])
        }
    }

    @Test @MainActor func configDependentLegacyCacheIsMarkedStale() throws {
        let document = NRQL_EditorDocument(text: "```lua\nreturn { rows = { { limit = config.limit } } }\n```")
        let query = try #require(document.cells.first?.query)
        let entry = WorkbookResultCache.Entry(
            schemaVersion: WorkbookResultCache.schemaVersion,
            ordinal: 0,
            sourceHash: WorkbookResultCache.sourceHash(document.cells[0]),
            kind: document.cells[0].kind.rawValue,
            state: .console([]),
            executedAt: Date(),
            appVersion: "test",
            connection: nil,
            documentConfig: nil,
            sqlFilePaths: nil,
            sqlSourceFiles: nil
        )
        try WorkbookResultCache.restore(entry, into: query)
        #expect(query.resultCacheIsStale)
        #expect(document.staleCellIds(profiles: .init()) == [document.cells[0].id])
    }

    @Test func editedCellDoesNotRestoreOldSourceHash() async throws {
        try await withTemporarySettings(enabled: true) { _, workbook in
            let cell = NrqlCell(text: "```lua\nreturn { rows = { { count = 1 } } }\n```")
            await cell.query.getData()
            try WorkbookResultCache.store(
                try #require(WorkbookResultCache.snapshot(for: cell, ordinal: 1)),
                workbook: workbook
            )
            let edited = NrqlCell(text: "```lua\nreturn { rows = { { count = 2 } } }\n```")
            #expect(WorkbookResultCache.entries(
                for: [.init(ordinal: 1, sourceHash: WorkbookResultCache.sourceHash(edited))],
                workbook: workbook
            ).isEmpty)
        }
    }

    @Test func corruptPayloadIsIgnored() async throws {
        try await withTemporarySettings(enabled: true) { _, workbook in
            let cell = NrqlCell(text: "```lua\nreturn { rows = { { count = 1 } } }\n```")
            await cell.query.getData()
            try WorkbookResultCache.store(
                try #require(WorkbookResultCache.snapshot(for: cell, ordinal: 1)),
                workbook: workbook
            )
            let directory = try #require(WorkbookResultCache.cacheDirectory(for: workbook))
            let cacheFile = try #require(try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .first(where: { $0.hasSuffix(".cache") }))
            try Data("corrupt".utf8).write(to: directory.appendingPathComponent(cacheFile))
            guard case .unreadable = WorkbookResultCache.diagnostic(
                for: .init(ordinal: 1, sourceHash: WorkbookResultCache.sourceHash(cell)),
                workbook: workbook
            ) else {
                Issue.record("Corrupt cache payload should be inspectable as unreadable")
                return
            }
            #expect(WorkbookResultCache.entries(
                for: [.init(ordinal: 1, sourceHash: WorkbookResultCache.sourceHash(cell))],
                workbook: workbook
            ).isEmpty)
            #expect(!FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(cacheFile).path
            ))
        }
    }

    @Test @MainActor func sqlColumnarPayloadRestoresWithoutNRQLConversion() async throws {
        try await withTemporarySettings(enabled: true) { _, workbook in
            let cell = NrqlCell(text: "```sql\nSELECT 42 AS answer\n```")
            await cell.query.getData()
            try WorkbookResultCache.store(
                try #require(WorkbookResultCache.snapshot(for: cell, ordinal: 1)),
                workbook: workbook
            )
            let entry = try #require(WorkbookResultCache.entries(
                for: [.init(ordinal: 1, sourceHash: WorkbookResultCache.sourceHash(cell))],
                workbook: workbook
            )[1])
            let restored = NrqlQuery(from: cell.text, kind: .sql)
            try WorkbookResultCache.restore(entry, into: restored)
            guard case .sqlLoaded(let result) = restored.state else {
                Issue.record("SQL cache did not restore columnar state")
                return
            }
            #expect(result.columnNames == ["answer"])
            #expect(restored.resultIsCached)
        }
    }

    @Test @MainActor func changedSQLSourceFileMakesCachedResultStale() async throws {
        try await withTemporarySettings(enabled: true) { folder, workbook in
            let csv = folder.appendingPathComponent("input.csv")
            try "value\n1\n".write(to: csv, atomically: true, encoding: .utf8)
            let cell = NrqlCell(text: "```sql\nSELECT * FROM 'input.csv'\n```")
            await cell.query.getData(workingDirectory: folder)
            try WorkbookResultCache.store(
                try #require(WorkbookResultCache.snapshot(for: cell, ordinal: 1)),
                workbook: workbook
            )
            try "value\n2\nupdated\n".write(to: csv, atomically: true, encoding: .utf8)
            let entry = try #require(WorkbookResultCache.entries(
                for: [.init(ordinal: 1, sourceHash: WorkbookResultCache.sourceHash(cell))],
                workbook: workbook
            )[1])
            let restored = NrqlQuery(from: cell.text, kind: .sql)
            try WorkbookResultCache.restore(entry, into: restored)
            #expect(restored.resultIsCached)
            #expect(restored.resultCacheIsStale)
        }
    }

    @Test @MainActor func failedRunIsRecordedWithoutReplacingValidResult() async throws {
        try await withTemporarySettings(enabled: true) { _, workbook in
            let cell = NrqlCell(text: "```lua\nreturn { rows = { { count = 9 } } }\n```")
            await cell.query.getData()
            try WorkbookResultCache.store(
                try #require(WorkbookResultCache.snapshot(for: cell, ordinal: 1)),
                workbook: workbook
            )

            cell.query.setState(.failed("Example query error"))
            try WorkbookResultCache.store(
                try #require(WorkbookResultCache.snapshot(for: cell, ordinal: 1)),
                workbook: workbook
            )

            let entry = try #require(WorkbookResultCache.entries(
                for: [.init(ordinal: 1, sourceHash: WorkbookResultCache.sourceHash(cell))],
                workbook: workbook
            )[1])
            guard case .tabular = entry.state else {
                Issue.record("A valid cached result should be preserved after an error")
                return
            }
            #expect(entry.error == "Example query error")
            #expect(entry.errorAt != nil)

            let restored = NrqlQuery(from: cell.text, kind: .lua)
            try WorkbookResultCache.restore(entry, into: restored)
            #expect(restored.resultContainer?.data.first?.numberFields["count"] == 9)
            #expect(restored.errorMessage == "Example query error")
            #expect(restored.lastExecutionErrorAt == entry.errorAt)
        }
    }

    @Test @MainActor func failedRunWithoutPriorResultRestoresAsFailed() async throws {
        try await withTemporarySettings(enabled: true) { _, workbook in
            let cell = NrqlCell(text: "```lua\nerror('cached failure')\n```")
            await cell.query.getData()
            try WorkbookResultCache.store(
                try #require(WorkbookResultCache.snapshot(for: cell, ordinal: 1)),
                workbook: workbook
            )

            let entry = try #require(WorkbookResultCache.entries(
                for: [.init(ordinal: 1, sourceHash: WorkbookResultCache.sourceHash(cell))],
                workbook: workbook
            )[1])
            #expect(entry.error != nil)
            let restored = NrqlQuery(from: cell.text, kind: .lua)
            try WorkbookResultCache.restore(entry, into: restored)
            #expect(restored.errorMessage?.contains("cached failure") == true)
            #expect(restored.lastExecutionErrorAt == entry.errorAt)
        }
    }

    @Test func clearRemovesWorkbookCacheAndRegistryEntry() async throws {
        try await withTemporarySettings(enabled: true) { _, workbook in
            let cell = NrqlCell(text: "```lua\nreturn { rows = { { count = 1 } } }\n```")
            await cell.query.getData()
            try WorkbookResultCache.store(
                try #require(WorkbookResultCache.snapshot(for: cell, ordinal: 1)),
                workbook: workbook
            )
            let directory = try #require(WorkbookResultCache.cacheDirectory(for: workbook))
            #expect(FileManager.default.fileExists(atPath: directory.path))
            try WorkbookResultCache.clear(for: workbook)
            #expect(!FileManager.default.fileExists(atPath: directory.path))
            #expect(!WorkbookResultCache.registeredDirectories.contains { $0.path == directory.path })
        }
    }

    @Test func serializedEntryContainsNoCredentialFields() async throws {
        try await withTemporarySettings(enabled: true) { _, workbook in
            let cell = NrqlCell(text: """
                ```cell_config
                var: result
                api-key: Production
                ```
                ```lua
                return { rows = { { count = 1 } } }
                ```
                """)
            await cell.query.getData()
            let entry = try #require(WorkbookResultCache.snapshot(for: cell, ordinal: 1))
            try WorkbookResultCache.store(entry, workbook: workbook)
            let directory = try #require(WorkbookResultCache.cacheDirectory(for: workbook))
            let name = try #require(try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .first(where: { $0.hasSuffix(".cache") }))
            let bytes = try Data(contentsOf: directory.appendingPathComponent(name))
            let serialized = try #require(String(data: bytes, encoding: .utf8))
            #expect(!serialized.contains("api-key"))
            #expect(!serialized.contains("NRAK-"))
            #expect(!serialized.contains("password"))
        }
    }

    private func withTemporarySettings<T: Sendable>(
        enabled: Bool,
        body: (URL, URL) async throws -> T
    ) async throws -> T {
        let defaults = WorkbookResultCache.Settings.defaults
        let old = (
            defaults.object(forKey: enabledKey),
            defaults.object(forKey: dedicatedKey),
            defaults.object(forKey: directoryKey),
            defaults.object(forKey: registryKey)
        )
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: folder)
            restore(old.0, key: enabledKey)
            restore(old.1, key: dedicatedKey)
            restore(old.2, key: directoryKey)
            restore(old.3, key: registryKey)
        }
        defaults.set(enabled, forKey: enabledKey)
        defaults.set(false, forKey: dedicatedKey)
        defaults.removeObject(forKey: directoryKey)
        defaults.removeObject(forKey: registryKey)
        return try await body(folder, folder.appendingPathComponent("Cache Workbook.nrmd"))
    }

    private func restore(_ value: Any?, key: String) {
        if let value { WorkbookResultCache.Settings.defaults.set(value, forKey: key) }
        else { WorkbookResultCache.Settings.defaults.removeObject(forKey: key) }
    }
}
