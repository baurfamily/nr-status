import AppKit
import SwiftUI

struct CachePreferencesView: View {
    @AppStorage(WorkbookResultCache.Settings.enabledKey, store: WorkbookResultCache.Settings.defaults) private var isEnabled = false
    @AppStorage(WorkbookResultCache.Settings.dedicatedLocationKey, store: WorkbookResultCache.Settings.defaults) private var usesDedicatedLocation = false
    @AppStorage(WorkbookResultCache.Settings.directoryKey, store: WorkbookResultCache.Settings.defaults) private var directoryPath = ""
    @State private var status = ""
    @State private var confirmsClear = false

    var body: some View {
        Form {
            Toggle("Cache workbook results", isOn: $isEnabled)
            Text(
                "Cached results allow workbooks to show their last successful tables and charts without " +
                "rerunning queries. Cache files can contain data returned by your queries."
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            Picker("Location", selection: $usesDedicatedLocation) {
                Text("Next to workbook").tag(false)
                Text("Dedicated directory").tag(true)
            }
            .pickerStyle(.radioGroup)
            .disabled(!isEnabled)

            if usesDedicatedLocation {
                HStack {
                    TextField("Cache directory", text: $directoryPath)
                        .disabled(true)
                    Button("Choose…") { chooseDirectory() }
                    if !directoryPath.isEmpty {
                        Button("Reveal") {
                            NSWorkspace.shared.activateFileViewerSelecting([
                                URL(fileURLWithPath: directoryPath, isDirectory: true)
                            ])
                        }
                    }
                }
            } else {
                Text("Each workbook uses a hidden sibling folder such as .My Workbook.cache.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Button("Clear All Cached Results", role: .destructive) {
                    confirmsClear = true
                }
                Spacer()
                Text(cacheSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !status.isEmpty {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .onAppear { WorkbookResultCache.Settings.migrateDefaults() }
        .confirmationDialog(
            "Clear all cached workbook results?",
            isPresented: $confirmsClear,
            titleVisibility: .visible
        ) {
            Button("Clear Cached Results", role: .destructive) {
                do {
                    try WorkbookResultCache.clearAll()
                    status = "Cached results cleared."
                } catch {
                    status = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .frame(minWidth: 600)
    }

    private var cacheSummary: String {
        let count = WorkbookResultCache.registeredDirectories.count
        let bytes = WorkbookResultCache.totalSize()
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(count) workbook cache\(count == 1 ? "" : "s") · \(size)"
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Cache Directory"
        if !directoryPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: directoryPath, isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            directoryPath = url.path
            status = "New workbooks will cache beneath this directory."
        }
    }
}
