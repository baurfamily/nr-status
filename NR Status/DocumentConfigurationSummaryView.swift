import SwiftUI

struct DocumentConfigurationSummary {
    struct Binding: Equatable {
        let name: String
        let value: String
        let expression: String?
        let variable: LuaRuntime.Variable
    }

    let author: String?
    let description: String?
    let bindings: [Binding]
    let fields: [(key: String, value: String)]

    static func make(text: String) throws -> Self {
        let connection = try NrqlConnection.parseDocumentConfig(text)
        let yaml = try ConfigurationYAML(text)
        let author = try yaml.scalarValue("author")
        let description = try yaml.scalarValue("description")

        var effectiveValues: [String: JSONValue] = [:]
        if !connection.variables.isEmpty {
            if let outcome = try? LuaRuntime.run("return config", config: connection).value,
               let value = try? JSONValue(luaValue: outcome),
               case .object(let fields) = value {
                effectiveValues = fields
            }
        }

        let bindings = connection.variables.map { variable in
            let effective = effectiveValues[variable.name]
                ?? (variable.value.flatMap { .string($0) })
            return Binding(
                name: variable.name,
                value: effective.map(Self.displayValue) ?? (variable.expression == nil ? "Not set" : "Unable to evaluate"),
                expression: variable.expression,
                variable: variable
            )
        }

        let fields = yaml.displayFields.filter {
            !["author", "description", "bindings"].contains($0.key)
        }
        return .init(author: author, description: description, bindings: bindings, fields: fields)
    }

    private static func displayValue(_ value: JSONValue) -> String {
        switch value {
        case .string(let string): return string
        case .null: return "null"
        case .object, .array:
            return (try? value.encodedText()) ?? "Unable to display value"
        case .number(let number): return number.description
        case .bool(let bool): return String(bool)
        }
    }
}

struct DocumentConfigurationSummaryView: View {
    let text: String
    var showsValidationError = true
    var onBindingChange: ((String, String) throws -> Void)?

    private var summary: Result<DocumentConfigurationSummary, Error> {
        Result { try DocumentConfigurationSummary.make(text: text) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch summary {
            case .success(let summary):
                if let author = summary.author {
                    Text(author)
                        .font(.title3.bold())
                        .textSelection(.enabled)
                }
                if let description = summary.description {
                    Text(description)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if summary.author == nil && summary.description == nil &&
                    summary.bindings.isEmpty && summary.fields.isEmpty {
                    Text("Uses the default API key and preferred accounts from Settings.")
                        .foregroundStyle(.secondary)
                } else if !summary.fields.isEmpty {
                    Text("Config")
                        .font(.headline)
                    ForEach(Array(summary.fields.enumerated()), id: \.offset) { _, field in
                        LabeledContent {
                            Text(field.value.isEmpty ? "Not set" : field.value)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            Text(field.key).foregroundStyle(.secondary)
                                .frame(width: 110, alignment: .leading)
                        }
                    }
                }
                if !summary.bindings.isEmpty {
                    Text("Bindings")
                        .font(.headline)
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        GridRow {
                            Text("Name").font(.caption.bold()).foregroundStyle(.secondary)
                            Text("Value").font(.caption.bold()).foregroundStyle(.secondary)
                        }
                        ForEach(summary.bindings, id: \.name) { binding in
                            GridRow {
                                Text(binding.name)
                                    .textSelection(.enabled)
                                if binding.variable.type != nil {
                                    DocumentBindingControl(
                                        name: binding.name,
                                        variable: binding.variable,
                                        value: jsonValue(for: binding.value, variable: binding.variable),
                                        onChange: onBindingChange
                                    )
                                } else {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(binding.value)
                                            .textSelection(.enabled)
                                        if let expression = binding.expression {
                                            Text(expression)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .textSelection(.enabled)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            case .failure(let error):
                if showsValidationError {
                    Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                } else {
                    Text("Editing document configuration…")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("document-configuration-summary")
    }

    private func jsonValue(
        for displayValue: String, variable: LuaRuntime.Variable
    ) -> JSONValue? {
        if variable.value != nil { return nil }
        return .string(displayValue)
    }
}
