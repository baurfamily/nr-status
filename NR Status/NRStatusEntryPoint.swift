import Darwin
import Foundation
import SwiftUI

@main
enum NRStatusEntryPoint {
    @MainActor static func main() async {
        let arguments = CommandLine.arguments
        if URL(fileURLWithPath: arguments[0]).lastPathComponent == "nrstatus" {
            let status = await WorkbookCLI.invoke(
                arguments: Array(arguments.dropFirst())
            )
            exit(status.rawValue)
        }
        NRQL_EditorApp.main()
    }
}
