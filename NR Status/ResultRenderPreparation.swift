import Foundation

enum PreparedResult: Equatable {
    case json(JSONValue, nodeCount: Int)
    case chart(NrdbResultContainer, sourceCount: Int)

    static func == (lhs: PreparedResult, rhs: PreparedResult) -> Bool {
        switch (lhs, rhs) {
        case let (.json(left, leftCount), .json(right, rightCount)):
            left == right && leftCount == rightCount
        case let (.chart(left, leftCount), .chart(right, rightCount)):
            left.results.data.count == right.results.data.count
                && leftCount == rightCount
        default:
            false
        }
    }
}

enum ResultPreparationInput: @unchecked Sendable {
    case json(JSONValue)
    case tabularJSON(NrdbResultContainer)
    case sqlJSON(SQLResult)
    case chart(NrdbResultContainer)
    case sqlChart(SQLResult)
}

enum ResultPreparation {
    static let chartPointLimit = 5_000
    static let jsonChildPageSize = 100
    static let promptDelay: Duration = .seconds(3)

    static func prepare(_ input: ResultPreparationInput) async throws -> PreparedResult {
        try Task.checkCancellation()
        switch input {
        case .json(let value):
            return .json(value, nodeCount: try countNodes(in: value))
        case .tabularJSON(let container):
            let value = try JSONValue(luaValue: LuaResultBridge.rowsValue(from: container))
            try Task.checkCancellation()
            return .json(value, nodeCount: try countNodes(in: value))
        case .sqlJSON(let result):
            let container = result.resultContainer()
            try Task.checkCancellation()
            let value = try JSONValue(luaValue: LuaResultBridge.rowsValue(from: container))
            return .json(value, nodeCount: try countNodes(in: value))
        case .chart(let container):
            let sourceCount = container.data.count
            let seriesCount = max(1, container.numberFieldNames.count)
            let display = try sampled(container, limit: max(1, chartPointLimit / seriesCount))
            return .chart(display, sourceCount: sourceCount)
        case .sqlChart(let result):
            let container = result.resultContainer()
            try Task.checkCancellation()
            let sourceCount = container.data.count
            let seriesCount = max(1, container.numberFieldNames.count)
            let display = try sampled(container, limit: max(1, chartPointLimit / seriesCount))
            return .chart(display, sourceCount: sourceCount)
        }
    }

    static func countNodes(in value: JSONValue) throws -> Int {
        var count = 0
        func visit(_ value: JSONValue) throws {
            try Task.checkCancellation()
            count += 1
            switch value {
            case .object(let fields):
                for child in fields.values { try visit(child) }
            case .array(let values):
                for child in values { try visit(child) }
            default:
                break
            }
        }
        try visit(value)
        return count
    }

    static func sampled(_ container: NrdbResultContainer, limit: Int) throws -> NrdbResultContainer {
        try Task.checkCancellation()
        guard container.data.count > limit else { return container }
        var copy = container
        let last = container.data.count - 1
        var rows: [NrdbResults.Datum] = []
        rows.reserveCapacity(limit)
        for index in 0..<limit {
            try Task.checkCancellation()
            let source = index * last / max(1, limit - 1)
            rows.append(container.data[source])
        }
        copy.results.data = rows
        return copy
    }

    static func search(_ value: JSONValue, text: String, limit: Int = 500) throws -> [JSONNode] {
        var matches: [JSONNode] = []
        func visit(_ node: JSONNode) throws {
            try Task.checkCancellation()
            if node.key.localizedCaseInsensitiveContains(text)
                || node.summary.localizedCaseInsensitiveContains(text) {
                matches.append(node)
                if matches.count >= limit { return }
            }
            for child in node.children ?? [] {
                guard matches.count < limit else { break }
                try visit(child)
            }
        }
        try visit(.init(key: "$", value: value))
        return matches
    }
}
