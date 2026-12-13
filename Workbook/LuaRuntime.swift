//
//  LuaRuntime.swift
//  NR Status
//

import Foundation
import LuaSwift
import Yams

/// Runs one Lua script in a fresh, sandboxed VM. A script supplies its result
/// either with a `return` statement or by calling `emit(value)`; `emit` wins.
struct LuaRuntime {
    static let instructionLimit = 10_000_000
    static let memoryLimit = 64_000_000

    struct Outcome {
        var value: LuaValue
        var output: [String]
    }

    /// Earlier cell results, available to scripts as `results.<name>` and `results[<index>]`.
    struct PriorResult {
        var name: String?
        var value: LuaValue
    }

    struct Variable: Codable, Equatable, Sendable {
        let name: String
        let expression: String?
        let value: String?
        let type: BindingType?
        let options: BindingOptions?

        enum BindingType: String, Codable, Equatable, Sendable {
            case select, slider, boolean, text, number, array
        }

        struct BindingOptions: Codable, Equatable, Sendable {
            var values: [String] = []
            var min: Double?
            var max: Double?
            var step: Double?
            var array: Bool = false
        }

        init(
            name: String, expression: String? = nil, value: String? = nil,
            type: BindingType? = nil, options: BindingOptions? = nil
        ) {
            self.name = name
            self.expression = expression
            self.value = value
            self.type = type
            self.options = options
        }

        var isWholeResponse: Bool { expression == nil && value == nil }

        static func isIdentifier(_ name: String) -> Bool {
            name.range(of: #"^[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil
                && !keywords.contains(name)
        }

        static func parse(_ record: [String: String]) throws -> Variable {
            let label = record["name"].flatMap { $0.isEmpty ? nil : " '\($0)'" } ?? ""
            let allowed = Set(["name", "expression", "value", "type", "options"])
            guard record.keys.allSatisfy(allowed.contains),
                  Set(record.keys) == ["name", "expression"] || Set(record.keys) == ["name", "value"]
                    || Set(record.keys).isSubset(of: ["name", "expression", "type", "options"])
                    || Set(record.keys).isSubset(of: ["name", "value", "type", "options"]),
                  let name = record["name"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  isIdentifier(name),
                  record["value"] != nil || record["expression"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                throw NrqlConnection.ConfigurationError(
                    message: "Binding\(label) requires a valid 'name' and exactly one of 'value' (literal text) or 'expression' (nonempty Lua)."
                )
            }
            let type = record["type"].flatMap(BindingType.init(rawValue:))
            if let rawType = record["type"], type == nil {
                throw NrqlConnection.ConfigurationError(message: "Unknown binding type '\(rawType)'.")
            }
            return Variable(
                name: name, expression: record["expression"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                value: record["value"], type: type
            )
        }

        static func parseDocument(_ record: [String: Node]) throws -> Variable {
            try parseDocument(record, allowingDraft: false)
        }

        private static func parseDocument(
            _ record: [String: Node], allowingDraft: Bool
        ) throws -> Variable {
            let allowed = Set(["name", "value", "expression", "type", "options"])
            guard record.keys.allSatisfy(allowed.contains) else {
                throw NrqlConnection.ConfigurationError(message: "Binding contains an unsupported field.")
            }
            func scalar(_ key: String) throws -> String? {
                guard let node = record[key] else { return nil }
                guard let scalar = node.scalar else {
                    throw NrqlConnection.ConfigurationError(message: "Binding '\(key)' must be a scalar.")
                }
                return node.null == nil ? scalar.string : ""
            }
            let rawName = try scalar("name") ?? ""
            let name = allowingDraft ? rawName : rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = try scalar("value")
            let rawExpression = try scalar("expression")
            let expression = allowingDraft ? rawExpression : rawExpression?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawType = try scalar("type")
            let type = rawType.flatMap(BindingType.init(rawValue:))
            if let rawType, type == nil {
                throw NrqlConnection.ConfigurationError(message: "Unknown binding type '\(rawType)'.")
            }
            guard allowingDraft || isIdentifier(name) else {
                throw NrqlConnection.ConfigurationError(message: "Binding requires a valid 'name'.")
            }
            guard allowingDraft ||
                    (value != nil) != (expression?.isEmpty == false) else {
                throw NrqlConnection.ConfigurationError(
                    message: "Binding '\(name)' requires exactly one of 'value' (literal text) or 'expression' (nonempty Lua)."
                )
            }
            var options = BindingOptions()
            if let optionsNode = record["options"] {
                if let values = optionsNode.sequence {
                    guard type == .select || type == .text || type == .array else {
                        throw NrqlConnection.ConfigurationError(message: "Binding '\(name)' options must match its type.")
                    }
                    options.values = try values.map { node in
                        guard let scalar = node.scalar else {
                            throw NrqlConnection.ConfigurationError(message: "Binding '\(name)' select options must be scalars.")
                        }
                        return node.null == nil ? scalar.string : ""
                    }
                } else if let mapping = optionsNode.mapping {
                    if type == .slider {
                        for field in mapping {
                        guard let key = field.key.scalar?.string,
                              let scalar = field.value.scalar,
                              let number = Double(scalar.string) else {
                            throw NrqlConnection.ConfigurationError(message: "Slider options for '\(name)' require numeric min, max, and step values.")
                        }
                        switch key {
                        case "min": options.min = number
                        case "max": options.max = number
                        case "step": options.step = number
                        default:
                            throw NrqlConnection.ConfigurationError(message: "Unknown slider option '\(key)' for '\(name)'.")
                        }
                    }
                    guard let min = options.min, let max = options.max, let step = options.step,
                          min <= max, step > 0 else {
                        throw NrqlConnection.ConfigurationError(message: "Slider '\(name)' requires min, max, and a positive step.")
                    }
                    } else if type == .text {
                        for field in mapping {
                            guard let key = field.key.scalar?.string, key == "array",
                                  let scalar = field.value.scalar else {
                                throw NrqlConnection.ConfigurationError(message: "Text binding options for '\(name)' must use array: true.")
                            }
                            options.array = scalar.string.lowercased() == "true"
                        }
                    } else {
                        throw NrqlConnection.ConfigurationError(message: "Binding '\(name)' options must be a list for select or a mapping for slider.")
                    }
                } else {
                    throw NrqlConnection.ConfigurationError(message: "Binding '\(name)' has invalid options.")
                }
            }
            if type == .select, options.values.isEmpty {
                throw NrqlConnection.ConfigurationError(message: "Select binding '\(name)' requires options.")
            }
            let variable = Variable(
                name: name, expression: expression, value: value,
                type: type, options: type == nil ? nil : options
            )
            if let value, !allowingDraft { try variable.validate(value: value) }
            return variable
        }

        func validate(value: String) throws {
            guard let type else { return }
            let invalid = { (message: String) in
                NrqlConnection.ConfigurationError(message: "Binding '\(name)': \(message)")
            }
            switch type {
            case .select:
                guard options?.values.contains(value) == true else {
                    throw invalid("'\(value)' is not one of the configured options.")
                }
            case .slider:
                guard let number = Double(value), number.isFinite,
                      let min = options?.min, let max = options?.max, let step = options?.step else {
                    throw invalid("slider value must be a finite number.")
                }
                let increments = (number - min) / step
                guard number >= min && number <= max,
                      abs(increments - increments.rounded()) <= 0.000_001 else {
                    throw invalid("slider value must be between \(min) and \(max) in steps of \(step).")
                }
            case .boolean:
                guard ["true", "false"].contains(value.lowercased()) else {
                    throw invalid("boolean value must be true or false.")
                }
            case .number:
                guard let number = Double(value), number.isFinite else {
                    throw invalid("number value must be a finite number.")
                }
            case .text, .array:
                break
            }
        }

        static func editableBindings(in metadata: String) -> [Variable] {
            guard let yaml = try? ConfigurationYAML(metadata),
                  let records = try? yaml.bindingMappings("bindings") else { return [] }
            return records.compactMap { record in
                try? parseDocument(record, allowingDraft: true)
            }
        }

        static func updatingBindings(_ bindings: [Variable], in metadata: String) throws -> String {
            let mappings = bindings.map { variable -> [(String, ConfigurationYAML.SelectorField)] in
                var fields: [(String, ConfigurationYAML.SelectorField)] = [
                    ("name", .scalar(variable.name))
                ]
                if let value = variable.value { fields.append(("value", .scalar(value))) }
                if let expression = variable.expression { fields.append(("expression", .scalar(expression))) }
                if fields.count == 1 { fields.append(("expression", .scalar(""))) }
                if let type = variable.type { fields.append(("type", .scalar(type.rawValue))) }
                if let options = variable.options {
                    if !options.values.isEmpty {
                        fields.append(("options", .strings(options.values)))
                    } else if let min = options.min, let max = options.max, let step = options.step {
                        fields.append(("options", .mapping([
                            (key: "min", value: formatNumber(min)),
                            (key: "max", value: formatNumber(max)),
                            (key: "step", value: formatNumber(step))
                        ])))
                    } else if options.array {
                        fields.append(("options", .mapping([(key: "array", value: "true")])))
                    }
                }
                return fields
            }
            return try ConfigurationYAML(metadata).updatingSelectorBindings("bindings", mappings: mappings)
        }

        private static func formatNumber(_ value: Double) -> String {
            if value.rounded() == value {
                return String(format: "%.0f", value)
            }
            return String(value)
        }
    }

    private static let keywords: Set<String> = [
        "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if",
        "in", "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while"
    ]
    static let reservedConfigFields: Set<String> = ["accounts", "api_key"]

    // `results` is a plain table (so a missing name is nil) behind a read-only proxy.
    private static let resultsPrelude = """
    local data = __results()
    __results = nil
    local copy = {}
    for index, value in ipairs(data.list) do copy[index] = value end
    for name, value in pairs(data.named) do copy[name] = value end
    results = setmetatable({}, {
        __index = copy,
        __len = function() return #data.list end,
        __newindex = function() error("results is read-only", 2) end,
    })
    """

    private static let configPrelude = """
    config = __config()
    __config = nil
    """

    private static let configReference = try! NSRegularExpression(pattern: #"\bconfig\b"#)

    static func referencesConfiguration(in code: String) -> Bool {
        configReference.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
    }

    // The Lua engine isn't safe to run from several threads at once, so runs take turns.
    private static let runLock = NSLock()

    static func run(
        _ script: String, results: [PriorResult] = [], config: NrqlConnection = NrqlConnection(),
        response: JSONValue? = nil, onOutput: (([String]) -> Void)? = nil
    ) throws -> Outcome {
        runLock.lock()
        defer { runLock.unlock() }
        return try runLocked(script, results: results, config: config, response: response, onOutput: onOutput)
    }

    private static func runLocked(
        _ script: String, results: [PriorResult], config: NrqlConnection, response: JSONValue?,
        onOutput: (([String]) -> Void)?
    ) throws -> Outcome {
        let engine = try LuaEngine(
            configuration: LuaEngineConfiguration(sandboxed: true, vmMemoryLimit: memoryLimit)
        )
        engine.setInstructionLimit(instructionLimit)

        // Callbacks may run on another thread, so collect through a box.
        final class Collected: @unchecked Sendable {
            var emitted: LuaValue?
            var output: [String] = []
        }
        let collected = Collected()
        defer { onOutput?(collected.output) }

        let resultsTable = LuaValue.table([
            "list": .array(results.map(\.value)),
            "named": .table(
                results.reduce(into: [:]) { table, result in
                    if let name = result.name { table[name] = result.value }
                }
            ),
        ])
        var fields: [String: LuaValue] = [
            "accounts": .array((config.accountIds ?? []).map { .number(Double($0)) })
        ]
        if let name = config.apiKeyName { fields["api_key"] = .string(name) }
        let configTable = LuaValue.table(fields)
        engine.registerFunction(name: "__config") { _ in configTable }
        try engine.run(configPrelude)

        for variable in config.variables {
            do {
                let value: LuaValue
                if let literal = variable.value {
                    try variable.validate(value: literal)
                    switch variable.type {
                    case .number, .slider:
                        guard let number = Double(literal) else {
                            throw NrqlConnection.ConfigurationError(message: "The binding requires a numeric value.")
                        }
                        value = .number(number)
                    case .boolean:
                        switch literal.lowercased() {
                        case "true": value = .bool(true)
                        case "false": value = .bool(false)
                        default:
                            throw NrqlConnection.ConfigurationError(message: "The binding requires a boolean value.")
                        }
                    case .array:
                        value = .array(literal.components(separatedBy: .newlines).filter { !$0.isEmpty }.map(LuaValue.string))
                    case .text where variable.options?.array == true:
                        value = .array(literal.components(separatedBy: .newlines).filter { !$0.isEmpty }.map(LuaValue.string))
                    default:
                        value = .string(literal)
                    }
                } else if let expression = variable.expression {
                    value = try engine.evaluate("return (\(expression))")
                } else {
                    throw NrqlConnection.ConfigurationError(message: "The binding requires a value or expression.")
                }
                if case .nil = value {
                    throw NrqlConnection.ConfigurationError(message: "The expression has no value.")
                }
                _ = try JSONValue(luaValue: value)
                engine.registerFunction(name: "__variable") { _ in value }
                try engine.run("local value = __variable(); __variable = nil; config.\(variable.name) = value")
            } catch {
                throw NrqlConnection.ConfigurationError(message: "Config variable '\(variable.name)': \(error.localizedDescription)")
            }
        }
        engine.registerFunction(name: "__results") { _ in resultsTable }
        try engine.run(resultsPrelude)
        if let response {
            let value = response.luaValue
            engine.registerFunction(name: "__response") { _ in value }
            try engine.run("local response = __response(); __response = nil; data = response.data; errors = response.errors; extensions = response.extensions")
        }

        engine.registerFunction(name: "emit") { arguments in
            collected.emitted = arguments.first ?? .nil
            return .nil
        }
        engine.registerFunction(name: "print") { arguments in
            collected.output.append(arguments.map(\.asString).joined(separator: "\t"))
            return .nil
        }

        let returned = try engine.evaluate(script)
        return Outcome(value: collected.emitted ?? returned, output: collected.output)
    }
}
