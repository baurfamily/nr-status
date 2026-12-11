import SwiftUI

struct JSONResultView: View {
    let value: JSONValue
    var onAddBinding: ((JSONNode) -> Void)?
    @State private var search = ""
    @State private var searchMatches: [JSONNode] = []
    @State private var isSearching = false
    @State private var showSearchPrompt = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Find in JSON", text: $search)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Find in JSON results")
            ForEach(Array(value.graphQLErrors.enumerated()), id: \.offset) { _, message in
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            ScrollView([.vertical, .horizontal]) {
                if search.isEmpty {
                    JSONNodeView(
                        node: JSONNode(key: "$", value: value),
                        onAddBinding: onAddBinding
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if isSearching {
                    searchProgress
                } else if searchMatches.isEmpty {
                    Text("No matches")
                        .foregroundStyle(.secondary)
                } else {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if searchMatches.count == 500 {
                            Text("Showing the first 500 matches.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(searchMatches) { node in
                            HStack(alignment: .top, spacing: 6) {
                                Text(node.displayPath + ":")
                                    .foregroundStyle(.secondary)
                                Text(node.summary)
                                    .textSelection(.enabled)
                            }
                            .contextMenu {
                                if let onAddBinding, node.canBind {
                                    Button("Add Binding to This Value…") { onAddBinding(node) }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(minHeight: 160, maxHeight: 520)
        }
        .font(.system(.body, design: .monospaced))
        .task(id: search) {
            await runSearch()
        }
    }

    @ViewBuilder private var searchProgress: some View {
        VStack(spacing: 8) {
            ProgressView()
            Text("Searching JSON…")
            if showSearchPrompt {
                Text("This search is taking a while.")
                HStack {
                    Button("Keep waiting") { showSearchPrompt = false }
                    Button("Cancel") { search = "" }
                }
            } else {
                Button("Cancel") { search = "" }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 100)
    }

    @MainActor private func runSearch() async {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        searchMatches = []
        showSearchPrompt = false
        guard !text.isEmpty else {
            isSearching = false
            return
        }
        isSearching = true
        do {
            try await Task.sleep(for: .milliseconds(200))
            let prompt = Task {
                try await Task.sleep(for: ResultPreparation.promptDelay)
                guard !Task.isCancelled else { return }
                showSearchPrompt = true
            }
            defer { prompt.cancel() }
            let worker = Task.detached {
                try ResultPreparation.search(value, text: text)
            }
            searchMatches = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
        } catch is CancellationError {
            return
        } catch {
            searchMatches = []
        }
        isSearching = false
        showSearchPrompt = false
    }
}

struct JSONNode: Identifiable, Sendable {
    enum PathComponent: Sendable {
        case field(String), index(Int)
    }

    let key: String
    let value: JSONValue
    var path: [PathComponent] = []
    var id: String { displayPath + "\u{0}" + key }

    var displayPath: String {
        "$" + path.map {
            switch $0 {
            case .field(let field): "." + field
            case .index(let index): "[\(index)]"
            }
        }.joined()
    }

    var childCount: Int {
        switch value {
        case .object(let fields): fields.count
        case .array(let values): values.count
        default: 0
        }
    }

    func children(limit: Int) -> [JSONNode] {
        switch value {
        case .object(let fields):
            return fields.lazy.prefix(limit).sorted { $0.key < $1.key }.map {
                JSONNode(key: $0.key, value: $0.value, path: path + [.field($0.key)])
            }
        case .array(let values):
            return values.prefix(limit).enumerated().map {
                JSONNode(key: "[\($0.offset)]", value: $0.element, path: path + [.index($0.offset + 1)])
            }
        default:
            return []
        }
    }

    var children: [JSONNode]? {
        switch value {
        case .object(let fields): fields.sorted { $0.key < $1.key }.map {
            JSONNode(key: $0.key, value: $0.value, path: path + [.field($0.key)])
        }
        case .array(let values): values.enumerated().map {
            JSONNode(key: "[\($0.offset)]", value: $0.element, path: path + [.index($0.offset + 1)])
        }
        default: nil
        }
    }

    var canBind: Bool {
        path.isEmpty || bindingExpression != nil
    }

    var bindingExpression: String? {
        guard case .field(let root) = path.first, ["data", "errors", "extensions"].contains(root) else { return nil }
        return root + path.dropFirst().map {
            switch $0 {
            case .field(let field):
                if LuaRuntime.Variable.isIdentifier(field) {
                    return "." + field
                }
                return "[\(BindingResult.luaString(field))]"
            case .index(let index): return "[\(index)]"
            }
        }.joined()
    }

    var suggestedBindingName: String {
        let lastField = path.reversed().compactMap { component -> String? in
            if case .field(let name) = component { return name }
            return nil
        }.first ?? "response"
        let name = lastField.replacingOccurrences(of: "[^A-Za-z0-9_]", with: "_", options: .regularExpression)
        if LuaRuntime.Variable.isIdentifier(name) { return name }
        return "value_" + name
    }

    var summary: String {
        switch value {
        case .object(let fields): return "{ \(fields.count) fields }"
        case .array(let values): return "[ \(values.count) items ]"
        default:
            do { return try value.encodedText() }
            catch { return "Invalid JSON value: \(error.localizedDescription)" }
        }
    }

    func displayValue(isExpanded: Bool) -> String? {
        guard isExpanded else { return summary }
        switch value {
        case .object(let fields): return fields.isEmpty ? "{}" : nil
        case .array(let values): return values.isEmpty ? "[]" : nil
        default: return summary
        }
    }

    func matches(_ search: String) -> Bool {
        search.isEmpty || key.localizedCaseInsensitiveContains(search)
            || summary.localizedCaseInsensitiveContains(search)
            || children?.contains(where: { $0.matches(search) }) == true
    }
}

private struct JSONNodeView: View {
    let node: JSONNode
    var onAddBinding: ((JSONNode) -> Void)?
    @State private var expanded: Bool
    @State private var visibleChildren = ResultPreparation.jsonChildPageSize

    init(node: JSONNode, onAddBinding: ((JSONNode) -> Void)? = nil) {
        self.node = node
        self.onAddBinding = onAddBinding
        _expanded = State(initialValue: node.childCount <= 100)
    }

    var body: some View {
        if node.childCount > 0 {
            let children = node.children(limit: visibleChildren)
            DisclosureGroup(isExpanded: $expanded) {
                ForEach(children) { child in
                    JSONNodeView(node: child, onAddBinding: onAddBinding)
                }
                if visibleChildren < node.childCount {
                    Button("Load next \(min(ResultPreparation.jsonChildPageSize, node.childCount - visibleChildren)) items") {
                        visibleChildren += ResultPreparation.jsonChildPageSize
                    }
                    .buttonStyle(.link)
                    .padding(.leading, 38)
                }
            } label: {
                label
            }
            .disclosureGroupStyle(JSONDisclosureGroupStyle())
        } else {
            label.padding(.leading, 18)
        }
    }

    private var label: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(node.key + ":").foregroundStyle(.secondary)
            if let value = node.displayValue(isExpanded: expanded) {
                Text(value).textSelection(.enabled)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .contextMenu {
            if let onAddBinding, node.canBind {
                Button("Add Binding to This Value…") { onAddBinding(node) }
            }
        }
    }
}

private struct JSONDisclosureGroupStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Button {
                    configuration.isExpanded.toggle()
                } label: {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 12, height: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(configuration.isExpanded ? "Collapse JSON node" : "Expand JSON node")
                configuration.label
            }
            if configuration.isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    configuration.content
                }
                .padding(.leading, 20)
            }
        }
    }
}
