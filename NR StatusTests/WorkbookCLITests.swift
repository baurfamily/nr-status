import Foundation
import Testing
@testable import NR_Status

@Suite(.serialized)
struct WorkbookCLITests {
    @Test func parsesInspectionAndFullRunOptions() throws {
        #expect(try WorkbookCLI.parse(["workbook", "inspect", "demo.nrmd", "--json"])
            == .inspect(workbook: "demo.nrmd", json: true))
        #expect(try WorkbookCLI.parse(["workbook", "run", "demo.nrmd", "--json"])
            == .run(.init(
                workbook: "demo.nrmd", cellSelector: nil, format: nil, output: nil,
                jsonSummary: true, recurringExports: true
            )))
    }

    @Test func parsesCellSelectionAndExtractionOptions() throws {
        #expect(try WorkbookCLI.parse([
            "workbook", "run", "demo.nrmd", "--cell", "Daily throughput",
            "--format", "csv", "--output", "-", "--no-recurring-exports",
        ]) == .run(.init(
            workbook: "demo.nrmd", cellSelector: "Daily throughput", format: .csv,
            output: "-", jsonSummary: false, recurringExports: false
        )))
    }

    @Test func supportsOptionSeparatorAndRejectsInvalidCombinations() throws {
        #expect(try WorkbookCLI.parse(["workbook", "inspect", "--", "-demo.nrmd"])
            == .inspect(workbook: "-demo.nrmd", json: false))
        #expect(throws: WorkbookCLI.CommandError.self) {
            try WorkbookCLI.parse(["workbook", "run", "demo.nrmd", "--format", "json"])
        }
        #expect(throws: WorkbookCLI.CommandError.self) {
            try WorkbookCLI.parse([
                "workbook", "run", "demo.nrmd", "--cell", "1", "--json",
            ])
        }
        #expect(throws: WorkbookCLI.CommandError.self) {
            try WorkbookCLI.parse([
                "workbook", "run", "demo.nrmd", "--cell", "1", "--cell", "2",
            ])
        }
    }

    @MainActor @Test func selectsOrdinalOrUniqueExactTitle() throws {
        let document = NRQL_EditorDocument(text: """
        # First
        prose

        ```cell_config
        title: Unique
        ```
        ```lua
        return { rows = { { value = 1 } } }
        ```

        ```cell_config
        title: Shared
        ```
        ```lua
        return { rows = { { value = 2 } } }
        ```

        ```cell_config
        title: Shared
        ```
        ```lua
        return { rows = { { value = 3 } } }
        ```
        """)
        #expect(try WorkbookCLI.selectCell("2", in: document).query.title == "Unique")
        #expect(try WorkbookCLI.selectCell("Unique", in: document).query.title == "Unique")
        var duplicateTitleFailed = false
        do {
            _ = try WorkbookCLI.selectCell("Shared", in: document)
        } catch {
            duplicateTitleFailed = true
        }
        #expect(duplicateTitleFailed)
    }

    @MainActor @Test func cliExportPolicyDoesNotPromptAndReportsMissingAuthorization() async {
        let workbook = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).nrmd")
        let document = NRQL_EditorDocument(text: """
        ```cell_config
        title: Recurring
        result-export:
          format: csv
          path: output.csv
          update: true
        ```
        ```lua
        return { rows = { { value = 42 } } }
        ```
        """)
        defer {
            try? FileManager.default.removeItem(at: workbook)
            try? FileManager.default.removeItem(at: workbook.deletingLastPathComponent().appendingPathComponent("output.csv"))
        }
        var documentCopy = document
        documentCopy.useSourceURL(workbook, restoreAsynchronously: false)
        await documentCopy.runAllQueries(exportPolicy: .authorizedOnly).value

        #expect(documentCopy.cells.first?.query.hasResult == true)
        #expect(documentCopy.cells.first?.query.resultExportError?
            .contains("approve") == true)
        #expect(!FileManager.default.fileExists(
            atPath: workbook.deletingLastPathComponent().appendingPathComponent("output.csv").path
        ))
    }

    @Test func installerRefusesNonSymlinksAndRepairsManagedLinks() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let oldManaged = UserDefaults.standard.string(forKey: CLIInstaller.managedPathKey)
        defer {
            if let oldManaged {
                UserDefaults.standard.set(oldManaged, forKey: CLIInstaller.managedPathKey)
            } else {
                UserDefaults.standard.removeObject(forKey: CLIInstaller.managedPathKey)
            }
        }
        UserDefaults.standard.removeObject(forKey: CLIInstaller.managedPathKey)

        let destination = root.appendingPathComponent("nrstatus")
        try Data("keep".utf8).write(to: destination)
        #expect(throws: CLIInstaller.InstallError.self) {
            try CLIInstaller.install(in: root)
        }
        try FileManager.default.removeItem(at: destination)

        let installed = try CLIInstaller.install(in: root)
        #expect(installed.path == destination.path)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: destination.path)
            == CLIInstaller.helperURL.path)
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.createSymbolicLink(
            at: destination, withDestinationURL: root.appendingPathComponent("missing-helper")
        )
        _ = try CLIInstaller.install(in: root)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: destination.path)
            == CLIInstaller.helperURL.path)
        #expect(try CLIInstaller.uninstall()?.path == destination.path)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }
}
