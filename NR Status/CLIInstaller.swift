import AppKit
import Foundation
import SwiftUI

enum CLIInstaller {
    static let managedPathKey = "managedNRStatusCLISymlink"

    enum InstallError: LocalizedError {
        case helperMissing
        case destinationExists(URL)
        case notManaged(URL)

        var errorDescription: String? {
            switch self {
            case .helperMissing:
                "The nrstatus helper is missing from this app bundle."
            case .destinationExists(let url):
                "Refusing to replace the existing item at \(url.path)."
            case .notManaged(let url):
                "The symlink at \(url.path) was not installed by NR Status."
            }
        }
    }

    static var helperURL: URL {
        NRStatusRuntime.appBundle.bundleURL
            .appendingPathComponent("Contents/Helpers/nrstatus")
    }

    static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin", isDirectory: true)
    }

    static var pathDirectories: [URL] {
        let environment = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let existing = environment.split(separator: ":")
            .map { path in
                URL(fileURLWithPath: String(path), isDirectory: true)
                    .standardizedFileURL
            }
            .filter {
                FileManager.default.isWritableFile(atPath: $0.path)
                    && !$0.path.hasSuffix("/Contents/Resources")
            }
        return Array(
            Set(existing + [defaultDirectory.standardizedFileURL])
        ).sorted { lhs, rhs in
            if lhs == defaultDirectory.standardizedFileURL { return true }
            if rhs == defaultDirectory.standardizedFileURL { return false }
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
    }

    static var managedSymlink: URL? {
        guard let path = UserDefaults.standard.string(forKey: managedPathKey),
              !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    static func install(in directory: URL) throws -> URL {
        let directory = directory.standardizedFileURL
        let helper = helperURL.standardizedFileURL
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw InstallError.helperMissing
        }
        if directory == defaultDirectory.standardizedFileURL {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
        }
        let destination = directory.appendingPathComponent("nrstatus")
        let existing = FileManager.default.fileExists(atPath: destination.path)
            || (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) != nil
        if existing {
            let isSymlink = (try? FileManager.default.destinationOfSymbolicLink(
                atPath: destination.path
            )) != nil
            guard isSymlink else {
                throw InstallError.destinationExists(destination)
            }
            guard managedSymlink == destination else {
                throw InstallError.notManaged(destination)
            }
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.createSymbolicLink(
            at: destination, withDestinationURL: helper
        )
        UserDefaults.standard.set(destination.path, forKey: managedPathKey)
        return destination
    }

    static func uninstall() throws -> URL? {
        guard let destination = managedSymlink else { return nil }
        let isSymlink = (try? FileManager.default.destinationOfSymbolicLink(
            atPath: destination.path
        )) != nil
        guard FileManager.default.fileExists(atPath: destination.path) || isSymlink else {
            UserDefaults.standard.removeObject(forKey: managedPathKey)
            return destination
        }
        guard isSymlink else {
            throw InstallError.destinationExists(destination)
        }
        try FileManager.default.removeItem(at: destination)
        UserDefaults.standard.removeObject(forKey: managedPathKey)
        return destination
    }

    static func revealHelper() {
        NSWorkspace.shared.activateFileViewerSelecting([helperURL])
    }
}

struct CLIInstallationPreferencesView: View {
    @State private var directories = CLIInstaller.pathDirectories
    @State private var selectedDirectory = CLIInstaller.defaultDirectory
    @State private var status = ""
    @State private var isError = false
    @State private var confirmsRepair = false

    var body: some View {
        Form {
            Section("Bundled helper") {
                LabeledContent("Location") {
                    Text(CLIInstaller.helperURL.path)
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Button("Reveal in Finder") {
                    CLIInstaller.revealHelper()
                }
            }

            Section("Install in PATH") {
                HStack {
                    Picker("Directory", selection: $selectedDirectory) {
                        ForEach(directories, id: \.self) { directory in
                            Text(directory.path).tag(directory)
                        }
                    }
                    Button("Choose…") { chooseDirectory() }
                }
                Text(pathNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button(buttonTitle) { requestInstall() }
                    if CLIInstaller.managedSymlink != nil {
                        Button("Uninstall Symlink", role: .destructive) { uninstall() }
                    }
                }
                if !status.isEmpty {
                    Text(status)
                        .foregroundStyle(isError ? .red : .secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding()
        .confirmationDialog(
            "Replace the existing NR Status symlink?",
            isPresented: $confirmsRepair,
            titleVisibility: .visible
        ) {
            Button("Replace Symlink") { install() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Current target: \(currentManagedTarget ?? "missing")\n" +
                "New target: \(CLIInstaller.helperURL.path)"
            )
        }
        .onAppear {
            directories = CLIInstaller.pathDirectories
            if let managed = CLIInstaller.managedSymlink {
                selectedDirectory = managed.deletingLastPathComponent()
                if !directories.contains(selectedDirectory) {
                    directories.append(selectedDirectory)
                }
            } else {
                selectedDirectory = CLIInstaller.defaultDirectory
            }
        }
    }

    private var buttonTitle: String {
        CLIInstaller.managedSymlink == nil
            ? "Install Command Line Tool"
            : "Install or Repair Symlink"
    }

    private var pathNote: String {
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        return path.contains(selectedDirectory.path)
            ? "This directory is currently in PATH."
            : "Add \(selectedDirectory.path) to PATH in your shell configuration, then restart the shell."
    }

    private var currentManagedTarget: String? {
        try? FileManager.default.destinationOfSymbolicLink(
            atPath: selectedDirectory.appendingPathComponent("nrstatus").path
        )
    }

    private func requestInstall() {
        let destination = selectedDirectory.standardizedFileURL.appendingPathComponent("nrstatus")
        if CLIInstaller.managedSymlink == destination,
           (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) != nil {
            confirmsRepair = true
        } else {
            install()
        }
    }

    private func install() {
        do {
            let destination = try CLIInstaller.install(in: selectedDirectory)
            status = "Installed \(destination.path)"
            isError = false
        } catch {
            status = error.localizedDescription
            isError = true
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Install Directory"
        panel.directoryURL = selectedDirectory
        guard panel.runModal() == .OK, let directory = panel.url?.standardizedFileURL else {
            return
        }
        if !directories.contains(directory) {
            directories.append(directory)
            directories.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        selectedDirectory = directory
    }

    private func uninstall() {
        do {
            if let destination = try CLIInstaller.uninstall() {
                status = "Removed \(destination.path)"
                isError = false
            }
        } catch {
            status = error.localizedDescription
            isError = true
        }
    }
}
