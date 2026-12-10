import Foundation

enum SQLSyntax {
    static func code(in sql: String) -> String {
        var characters = Array(sql)
        var quote: Character?
        var lineComment = false
        var blockComment = false
        var index = 0
        while index < characters.count {
            let current = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if lineComment {
                if current == "\n" {
                    lineComment = false
                } else {
                    characters[index] = " "
                }
            } else if blockComment {
                if current == "*", next == "/" {
                    characters[index] = " "
                    characters[index + 1] = " "
                    blockComment = false
                    index += 1
                } else {
                    characters[index] = " "
                }
            } else if let delimiter = quote {
                characters[index] = " "
                if current == delimiter {
                    if next == delimiter {
                        characters[index + 1] = " "
                        index += 1
                    } else {
                        quote = nil
                    }
                }
            } else if current == "'" || current == "\"" {
                quote = current
                characters[index] = " "
            } else if current == "-", next == "-" {
                characters[index] = " "
                characters[index + 1] = " "
                lineComment = true
                index += 1
            } else if current == "/", next == "*" {
                characters[index] = " "
                characters[index + 1] = " "
                blockComment = true
                index += 1
            }
            index += 1
        }
        return String(characters)
    }

    static func references(_ identifier: String, in sql: String) -> Bool {
        let pattern = #"(?i)(?<![A-Za-z0-9_])"# + NSRegularExpression.escapedPattern(for: identifier)
            + #"(?![A-Za-z0-9_])"#
        return code(in: sql).range(of: pattern, options: .regularExpression) != nil
    }
}
