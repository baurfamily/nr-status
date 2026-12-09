import Foundation
import LanguageSupport
import RegexBuilder

extension LanguageConfiguration {
    static func duckdb(_ languageService: LanguageService? = nil) -> LanguageConfiguration {
        let identifier: Regex<Substring> = Regex {
            ChoiceOf {
                Regex {
                    ChoiceOf {
                        "a"..."z"
                        "A"..."Z"
                        "_"
                    }
                    ZeroOrMore {
                        ChoiceOf {
                            "a"..."z"
                            "A"..."Z"
                            "0"..."9"
                            "_"
                            "$"
                        }
                    }
                }
                Regex { "\""; OneOrMore { /[^\"]/ }; "\"" }
                Regex { "$"; decimalLit }
            }
        }
        return LanguageConfiguration(
            name: "DuckDB SQL",
            supportsSquareBrackets: false,
            supportsCurlyBrackets: true,
            caseInsensitiveReservedIdentifiers: true,
            stringRegex: /'(?:''|[^'])*'/,
            characterRegex: nil,
            numberRegex: Regex {
                optNegation
                ChoiceOf {
                    Regex { decimalLit; "."; decimalLit; Optionally { exponentLit } }
                    Regex { decimalLit; exponentLit }
                    decimalLit
                }
            },
            singleLineComment: "--",
            nestedComment: (open: "/*", close: "*/"),
            identifierRegex: identifier,
            operatorRegex: nil,
            reservedIdentifiers: SQLCompletion.keywords,
            reservedOperators: ["QUALIFY", "COLUMNS", "PIVOT", "UNPIVOT", "COPY", "EXCLUDE", "REPLACE"],
            languageService: languageService
        )
    }
}

enum SQLCompletion {
    static let keywords = [
        "ALL", "ALTER", "AND", "AS", "ASC", "ATTACH", "BETWEEN", "BY", "CASE", "CAST", "COLUMNS",
        "COPY", "CREATE", "CROSS", "DELETE", "DESC", "DESCRIBE", "DISTINCT", "DROP", "ELSE", "END",
        "EXCEPT", "EXCLUDE", "EXISTS", "EXPORT", "FILTER", "FIRST", "FOLLOWING", "FROM", "FULL", "GROUP",
        "HAVING", "ILIKE", "IN", "INNER", "INSERT", "INSTALL", "INTERSECT", "INTO", "IS", "JOIN", "LAST",
        "LATERAL", "LEFT", "LIKE", "LIMIT", "LOAD", "NOT", "NULL", "NULLS", "OFFSET", "ON", "ONLY", "OR",
        "ORDER", "OUTER", "OVER", "PARTITION", "PIVOT", "POSITIONAL", "PRAGMA", "PRECEDING", "QUALIFY",
        "REPLACE", "RETURNING", "RIGHT", "ROWS", "SAMPLE", "SELECT", "SEMI", "SET", "SHOW", "TABLE",
        "THEN", "TO", "TRUE", "FALSE", "UNION", "UNPIVOT", "UPDATE", "USING", "VALUES", "VIEW", "WHEN",
        "WHERE", "WINDOW", "WITH",
        "READ_CSV", "READ_CSV_AUTO", "READ_JSON", "READ_JSON_AUTO", "READ_PARQUET",
    ]

    static func items(text: String, location: Int, scope: LuaCompletion.Scope) -> ([NrqlCompletion.Item], NSRange) {
        let prefixRange = (text as NSString).range(
            of: #"[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression,
            range: NSRange(location: 0, length: location)
        )
        let range = prefixRange.location == NSNotFound ? NSRange(location: location, length: 0) : prefixRange
        let prefix = (text as NSString).substring(with: range).lowercased()
        var items = keywords.filter { $0.lowercased().hasPrefix(prefix) }.map {
            NrqlCompletion.Item(
                name: $0, kind: .keyword, detail: "SQL", insertText: $0, documentation: "DuckDB SQL keyword or function"
            )
        }
        items += scope.names.filter { $0.lowercased().hasPrefix(prefix) }.map {
            NrqlCompletion.Item(
                name: $0, kind: .variable, detail: "result table", insertText: $0,
                documentation: "Upstream workbook result"
            )
        }
        items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return (items, range)
    }
}
