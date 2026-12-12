//
//  MarkdownView.swift
//  NR Status
//

import SwiftUI

enum MarkdownCellLink {
    static func url(title: String) -> URL? {
        guard !title.isEmpty,
              let encoded = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return nil }
        return URL(string: "nr-status-cell://cell/\(encoded)")
    }

    static func title(fromDestination destination: String) -> String? {
        if let url = URL(string: destination),
           let title = title(from: url) {
            return title
        }
        if destination.hasPrefix("#") {
            let title = String(destination.dropFirst())
            return title.isEmpty ? nil : title.removingPercentEncoding ?? title
        }
        if !destination.contains("/"), !destination.contains(":") {
            let title = destination.removingPercentEncoding ?? destination
            return title.isEmpty ? nil : title
        }
        guard let url = URL(string: destination),
              url.scheme == nil,
              url.host == nil,
              !destination.contains("/"),
              !destination.contains(":")
        else { return nil }
        let title = url.path.removingPercentEncoding ?? destination
        return title.isEmpty ? nil : title
    }

    static func title(from url: URL) -> String? {
        if url.scheme == "nr-status-cell", url.host == "cell" {
            let title = url.path.dropFirst().description
            return title.isEmpty ? nil : title.removingPercentEncoding ?? title
        }
        if url.scheme == nil, url.host == nil {
            if url.absoluteString.hasPrefix("#") {
                let title = String(url.absoluteString.dropFirst())
                return title.isEmpty ? nil : title.removingPercentEncoding ?? title
            }
            let title = url.path.removingPercentEncoding ?? url.path
            return title.isEmpty ? nil : title
        }
        return nil
    }
}

/// The block-level Markdown that notebook cells use: headings, paragraphs, lists,
/// quotes, code blocks and rules. Inline styling is left to `AttributedString`.
enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullets([String])
    case numbered([String])
    case quote(String)
    case code(String)
    case rule
    case table(headers: [String], rows: [[String]])
}

enum MarkdownParser {
    static func blocks(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var bullets: [String] = []
        var numbered: [String] = []
        var quote: [String] = []

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            if !bullets.isEmpty { blocks.append(.bullets(bullets)) }
            if !numbered.isEmpty { blocks.append(.numbered(numbered)) }
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: " "))) }
            paragraph = []; bullets = []; numbered = []; quote = []
        }

        var code: [String]?
        let lines = text.components(separatedBy: "\n")
        var lineIndex = 0
        while lineIndex < lines.count {
            let line = lines[lineIndex]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if code != nil {
                if trimmed == "```" {
                    blocks.append(.code(code!.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(line)
                }
            } else if trimmed.hasPrefix("```") {
                flush()
                code = []
            } else if trimmed.isEmpty {
                flush()
            } else if let table = tableParts(lines: lines, startingAt: lineIndex) {
                flush()
                blocks.append(.table(headers: table.headers, rows: table.rows))
                lineIndex = table.nextIndex
                continue
            } else if let heading = headingParts(trimmed) {
                flush()
                blocks.append(.heading(level: heading.level, text: heading.text))
            } else if trimmed.count >= 3, trimmed.allSatisfy({ $0 == "-" }) || trimmed.allSatisfy({ $0 == "*" }) {
                flush()
                blocks.append(.rule)
            } else if let item = bulletItem(trimmed) {
                if bullets.isEmpty { flush() }
                bullets.append(item)
            } else if let item = numberedItem(trimmed) {
                if numbered.isEmpty { flush() }
                numbered.append(item)
            } else if trimmed.hasPrefix(">") {
                if quote.isEmpty { flush() }
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
            } else {
                if !bullets.isEmpty || !numbered.isEmpty || !quote.isEmpty { flush() }
                paragraph.append(trimmed)
            }
            lineIndex += 1
        }
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    private static func tableParts(lines: [String], startingAt index: Int) -> (headers: [String], rows: [[String]], nextIndex: Int)? {
        guard index + 1 < lines.count,
              let headers = tableRow(lines[index]),
              let separators = tableRow(lines[index + 1]),
              headers.count == separators.count,
              separators.count > 0,
              separators.allSatisfy(isTableSeparator)
        else { return nil }

        var rows: [[String]] = []
        var nextIndex = index + 2
        while nextIndex < lines.count {
            let trimmed = lines[nextIndex].trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  let row = tableRow(lines[nextIndex]),
                  row.contains(where: { !$0.isEmpty }) || trimmed.contains("|")
            else { break }
            var normalized = row
            if normalized.count < headers.count {
                normalized.append(contentsOf: Array(repeating: "", count: headers.count - normalized.count))
            } else if normalized.count > headers.count {
                normalized.removeLast(normalized.count - headers.count)
            }
            rows.append(normalized)
            nextIndex += 1
        }
        return (headers, rows, nextIndex)
    }

    private static func tableRow(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }

        var cells: [String] = []
        var cell = ""
        var escaped = false
        for character in trimmed {
            if escaped {
                if character == "|" { cell.append("|") }
                else { cell.append("\\"); cell.append(character) }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
            }
        }
        if escaped { cell.append("\\") }
        cells.append(cell.trimmingCharacters(in: .whitespaces))

        if trimmed.hasPrefix("|") { cells.removeFirst() }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|") { cells.removeLast() }
        return cells.isEmpty ? nil : cells
    }

    private static func isTableSeparator(_ text: String) -> Bool {
        var value = text.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix(":") { value.removeFirst() }
        if value.hasSuffix(":") { value.removeLast() }
        return value.count >= 3 && value.allSatisfy { $0 == "-" }
    }

    private static func headingParts(_ line: String) -> (level: Int, text: String)? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level), line.dropFirst(level).first == " " else { return nil }
        return (level, line.dropFirst(level).trimmingCharacters(in: .whitespaces))
    }

    private static func bulletItem(_ line: String) -> String? {
        guard let first = line.first, "-*+".contains(first), line.dropFirst().first == " " else { return nil }
        return line.dropFirst(2).trimmingCharacters(in: .whitespaces)
    }

    private static func numberedItem(_ line: String) -> String? {
        let digits = line.prefix { $0.isNumber }
        let rest = line.dropFirst(digits.count)
        guard !digits.isEmpty, rest.hasPrefix(". ") else { return nil }
        return rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
    }

    /// Inline Markdown (emphasis, code, links) as styled text.
    static func inline(_ text: String, enableCellLinks: Bool = false) -> AttributedString {
        let source = enableCellLinks ? cellLinkSource(text) : text
        return (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private static func cellLinkSource(_ text: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: "\\[([^\\]]+)\\]\\(([^)]+)\\)") else { return text }
        let nsText = text as NSString
        var source = text
        let matches = expression.matches(in: text, range: NSRange(location: 0, length: nsText.length)).reversed()
        for match in matches {
            guard match.numberOfRanges >= 3,
                  let destinationRange = Range(match.range(at: 2), in: text)
            else { continue }
            let destination = String(text[destinationRange]).trimmingCharacters(in: .whitespaces)
            guard let title = MarkdownCellLink.title(fromDestination: destination),
                  let encoded = MarkdownCellLink.url(title: title)?.absoluteString
            else { continue }
            let labelRange = Range(match.range(at: 1), in: text)!
            let label = String(text[labelRange])
            let fullRange = Range(match.range, in: source)!
            source.replaceSubrange(fullRange, with: "[\(label)](\(encoded))")
        }
        return source
    }

    // MARK: HTML

    static func html(_ text: String) -> String {
        blocks(text).map { block -> String in
            switch block {
            case .heading(let level, let text):
                return "<h\(level)>\(inlineHTML(text))</h\(level)>"
            case .paragraph(let text):
                return "<p>\(inlineHTML(text))</p>"
            case .bullets(let items):
                return "<ul>" + items.map { "<li>\(inlineHTML($0))</li>" }.joined() + "</ul>"
            case .numbered(let items):
                return "<ol>" + items.map { "<li>\(inlineHTML($0))</li>" }.joined() + "</ol>"
            case .quote(let text):
                return "<blockquote>\(inlineHTML(text))</blockquote>"
            case .code(let text):
                return "<pre>\(escape(text))</pre>"
            case .rule:
                return "<hr>"
            case .table(let headers, let rows):
                let headerCells = headers.map { "<th>\(inlineHTML($0))</th>" }.joined()
                let bodyRows = rows.map { row in
                    "<tr>" + row.map { "<td>\(inlineHTML($0))</td>" }.joined() + "</tr>"
                }.joined(separator: "\n")
                return "<table>\n<thead>\n<tr>\(headerCells)</tr>\n</thead>\n<tbody>\n\(bodyRows)\n</tbody>\n</table>"
            }
        }.joined(separator: "\n")
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func inlineHTML(_ text: String) -> String {
        var html = escape(text)
        let rules: [(String, String)] = [
            (#"`([^`]+)`"#, "<code>$1</code>"),
            (#"\*\*(.+?)\*\*"#, "<strong>$1</strong>"),
            (#"\*(.+?)\*"#, "<em>$1</em>"),
            (#"\[([^\]]+)\]\(([^)]+)\)"#, #"<a href="$2">$1</a>"#),
        ]
        for (pattern, template) in rules {
            html = html.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return html
    }
}

/// Renders Markdown text.
struct MarkdownView: View {
#if WORKBOOK_WIDGET
    private let workbookTextSize = CGFloat(13)
#else
    @Environment(\.workbookTextSize) private var workbookTextSize
#endif
    let blocks: [MarkdownBlock]
    let openURLHandler: ((URL) -> OpenURLAction.Result)?

    init(text: String, onOpenURL: ((URL) -> OpenURLAction.Result)? = nil) {
        blocks = MarkdownParser.blocks(text)
        openURLHandler = onOpenURL
    }
    init(blocks: [MarkdownBlock], onOpenURL: ((URL) -> OpenURLAction.Result)? = nil) {
        self.blocks = blocks
        openURLHandler = onOpenURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            openURLHandler?(url) ?? .systemAction
        })
    }

    @ViewBuilder private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(MarkdownParser.inline(text, enableCellLinks: openURLHandler != nil))
                .font(.system(size: workbookTextSize * (level == 1 ? 2.0 : level == 2 ? 1.6 : level == 3 ? 1.35 : 1.15),
                              weight: level <= 3 ? .semibold : .bold))
        case .paragraph(let text):
            Text(MarkdownParser.inline(text, enableCellLinks: openURLHandler != nil))
                .font(.system(size: workbookTextSize))
        case .bullets(let items):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Text("•  ") + Text(MarkdownParser.inline(item, enableCellLinks: openURLHandler != nil))
                }
            }
            .font(.system(size: workbookTextSize))
        case .numbered(let items):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    Text("\(index + 1).  ") + Text(MarkdownParser.inline(item, enableCellLinks: openURLHandler != nil))
                }
            }
            .font(.system(size: workbookTextSize))
        case .quote(let text):
            Text(MarkdownParser.inline(text, enableCellLinks: openURLHandler != nil))
                .font(.system(size: workbookTextSize))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.secondary).frame(width: 3) }
        case .code(let text):
            Text(text)
                .font(.system(size: workbookTextSize, design: .monospaced))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
        case .rule:
            Divider()
        case .table(let headers, let rows):
            VStack(alignment: .leading, spacing: 0) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                            Text(MarkdownParser.inline(header, enableCellLinks: openURLHandler != nil))
                                .fontWeight(.semibold)
                        }
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(MarkdownParser.inline(cell, enableCellLinks: openURLHandler != nil))
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

#Preview {
    MarkdownView(text: "# Title\n\nSome *emphasis* and `code`.\n\n- one\n- two\n\n> quoted")
        .padding()
}
