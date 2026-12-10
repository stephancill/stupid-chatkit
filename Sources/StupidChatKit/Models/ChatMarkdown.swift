import Foundation

/// What a line of a Markdown message is, beyond a paragraph.
enum ChatMarkdownBlock: Hashable {
    case heading(level: Int)
    /// A list item. `marker` is the bullet or number its lines are set in by.
    case item(depth: Int, marker: String)
    case code
}

enum ChatMarkdownBlockAttribute: AttributedStringKey {
    typealias Value = ChatMarkdownBlock
    static let name = "ChatMarkdownBlock"
}

/// Parses messages' Markdown. The blocks are found line by line, so a message keeps its own line breaks, and the text
/// in them is inline CommonMark. Raw HTML stays text.
enum ChatMarkdown {
    static func parse(_ text: String) -> AttributedString {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [AttributedString] = []
        var paragraph: [String] = []
        var item: (depth: Int, marker: String)?

        func endParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(inline(paragraph.joined(separator: "\n")))
            paragraph = []
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            if let fence = line.prefixMatch(of: /(\s*)(```+|~~~+)([^`]*)$/) {
                endParagraph()
                let indent = fence.1.count
                var code: [String] = []
                while index < lines.count {
                    let next = lines[index]
                    index += 1
                    let trimmed = next.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix(fence.2), trimmed.allSatisfy({ $0 == fence.2.first }) { break }
                    code.append(String(next.dropFirst(min(indent, next.prefix(while: \.isWhitespace).count))))
                }
                if !code.isEmpty {
                    blocks.append(AttributedString(code.joined(separator: "\n")).with(.code))
                }
            } else if let heading = line.prefixMatch(of: /\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$/) {
                endParagraph()
                item = nil
                blocks.append(inline(String(heading.2)).with(.heading(level: heading.1.count)))
            } else if line.contains("|"), index < lines.count, isTableRule(lines[index]) {
                endParagraph()
                item = nil
                index += 1
                var rows: [[String]] = []
                while index < lines.count, lines[index].contains("|") {
                    rows.append(cells(of: lines[index]))
                    index += 1
                }
                blocks.append(table(header: cells(of: line), rows: rows))
            } else if line.wholeMatch(of: /\s{0,3}(-\s*){3,}|\s{0,3}(\*\s*){3,}|\s{0,3}(_\s*){3,}/) != nil {
                endParagraph()
                item = nil
                // The blank lines around it already part the text.
            } else if let found = line.wholeMatch(of: /(\s*)([-*+]|\d{1,9}[.)])\s+(.*)/) {
                endParagraph()
                let spaces = found.1.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                let depth = min(spaces / 2, item.map { $0.depth + 1 } ?? 0)
                var text = String(found.3)
                var marker = found.2.first?.isNumber == true ? String(found.2) : "•"
                if let task = text.prefixMatch(of: /\[([ xX])\]\s+/) {
                    marker = task.1 == " " ? "☐" : "☑"
                    text.removeSubrange(task.range)
                }
                item = (depth, marker)
                blocks.append((AttributedString(marker + "\t") + inline(text)).with(.item(depth: depth, marker: marker)))
            } else if let item, line.first?.isWhitespace == true, !line.allSatisfy(\.isWhitespace) {
                // The rest of an item, in line with its text.
                endParagraph()
                let text = inline(line.trimmingCharacters(in: .whitespaces))
                blocks.append((AttributedString("\t") + text).with(.item(depth: item.depth, marker: item.marker)))
            } else {
                if line.allSatisfy(\.isWhitespace) {
                    // An item's next paragraph may follow.
                } else {
                    item = nil
                }
                paragraph.append(line)
            }
        }
        endParagraph()

        var result = AttributedString()
        for (position, block) in blocks.enumerated() {
            result += block
            guard position < blocks.count - 1 else { break }
            var newline = AttributedString("\n")
            // Part of the paragraph it ends, which is how it's laid out; but a code block's background ends with it.
            if let last = block.runs.last?[ChatMarkdownBlockAttribute.self], last != .code {
                newline[ChatMarkdownBlockAttribute.self] = last
            }
            result += newline
        }
        return result
    }

    private static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    // MARK: Tables

    private static func isTableRule(_ line: String) -> Bool {
        line.contains("|") && line.contains("-") && line.wholeMatch(of: /[\s|:\-]+/) != nil
    }

    private static func cells(of line: String) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|"), !row.hasSuffix("\\|") { row.removeLast() }
        return row.replacingOccurrences(of: "\\|", with: "\u{0}").components(separatedBy: "|").map {
            $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{0}", with: "|")
        }
    }

    /// A bubble is too narrow for columns: each row is its first cell in bold over the others, named by their columns
    /// when there are several.
    private static func table(header: [String], rows: [[String]]) -> AttributedString {
        var result = AttributedString()
        for (position, row) in rows.enumerated() {
            if position > 0 { result += AttributedString("\n\n") }
            var lines: [AttributedString] = []
            if let first = row.first, !first.isEmpty { lines.append(inline(first).bold()) }
            for (column, cell) in row.enumerated().dropFirst() where !cell.isEmpty {
                let name = column < header.count ? header[column] : ""
                lines.append(row.count > 2 && !name.isEmpty ? inline(name) + AttributedString(": ") + inline(cell) : inline(cell))
            }
            for (position, line) in lines.enumerated() {
                if position > 0 { result += AttributedString("\n") }
                result += line
            }
        }
        return result
    }
}

private extension AttributedString {
    func with(_ block: ChatMarkdownBlock) -> AttributedString {
        var copy = self
        copy[ChatMarkdownBlockAttribute.self] = block
        return copy
    }

    func bold() -> AttributedString {
        var copy = self
        for run in runs {
            copy[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(.stronglyEmphasized)
        }
        return copy
    }
}
