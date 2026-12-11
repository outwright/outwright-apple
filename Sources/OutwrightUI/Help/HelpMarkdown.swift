// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The fixed subset of Markdown a help topic may use: headings (`#` to `###`), paragraphs, `-` and
/// `1.` lists, `**bold**`, `` `code` ``, fenced code and `[text](https://…)` links. Anything else is
/// refused, so a topic can never carry a picture, HTML or a link that is not to the web.
enum HelpMarkdown {
    static func parse(_ lines: [Substring], firstLine: Int) throws(HelpError) -> [HelpBlock] {
        var blocks: [HelpBlock] = []
        var cursor = 0
        while cursor < lines.count {
            let line = lines[cursor]
            let number = firstLine + cursor
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                cursor += 1
            } else if line.hasPrefix("    ") || line.hasPrefix("\t") {
                // Indented code.
                throw HelpError.outsideSubset(line: number)
            } else if line.hasPrefix("```") {
                var code: [Substring] = []
                cursor += 1
                while cursor < lines.count, !lines[cursor].hasPrefix("```") {
                    code.append(lines[cursor])
                    cursor += 1
                }
                guard cursor < lines.count else { throw HelpError.outsideSubset(line: number) }
                blocks.append(.code(code.joined(separator: "\n")))
                cursor += 1
            } else if line.hasPrefix("#") {
                let hashes = line.prefix { $0 == "#" }.count
                guard (1...3).contains(hashes), line.dropFirst(hashes).first == " " else {
                    throw HelpError.outsideSubset(line: number)
                }
                blocks.append(.heading(hashes, try inline(line.dropFirst(hashes + 1), line: number)))
                cursor += 1
            } else if marker(line) != nil {
                let (block, next) = try list(lines, from: cursor, firstLine: firstLine)
                blocks.append(block)
                cursor = next
            } else {
                var text: [Substring] = []
                let start = cursor
                while cursor < lines.count, !isBlank(lines[cursor]), !startsBlock(lines[cursor]) {
                    try refuse(lines[cursor], line: firstLine + cursor)
                    text.append(lines[cursor].trimmingCharacters(in: .whitespaces)[...])
                    cursor += 1
                }
                blocks.append(.paragraph(try inline(Substring(text.joined(separator: " ")), line: firstLine + start)))
            }
        }
        return blocks
    }

    private enum Marker { case bullet, number }

    private static func marker(_ line: Substring) -> Marker? {
        if line.hasPrefix("- ") { return .bullet }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        if (1...3).contains(digits.count), line.dropFirst(digits.count).hasPrefix(". ") { return .number }
        return nil
    }

    private static func isBlank(_ line: Substring) -> Bool { line.trimmingCharacters(in: .whitespaces).isEmpty }

    private static func startsBlock(_ line: Substring) -> Bool {
        line.hasPrefix("#") || line.hasPrefix("```") || marker(line) != nil
    }

    private static func list(
        _ lines: [Substring], from start: Int, firstLine: Int
    ) throws(HelpError) -> (HelpBlock, Int) {
        let kind = marker(lines[start])
        var items: [Substring] = []
        var numbers: [Int] = []
        var next = start
        while next < lines.count {
            let line = lines[next]
            if let found = marker(line), found == kind {
                let content = found == .bullet ? line.dropFirst(2) : line.drop { $0 != "." }.dropFirst(2)
                items.append(content.trimmingCharacters(in: .whitespaces)[...])
                numbers.append(firstLine + next)
            } else if line.hasPrefix("  "), !isBlank(line), !items.isEmpty {
                try refuse(line, line: firstLine + next)
                items[items.count - 1] += " " + line.trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
            next += 1
        }
        var out: [AttributedString] = []
        for (item, number) in zip(items, numbers) { out.append(try inline(item, line: number)) }
        return (kind == .bullet ? .bullets(out) : .numbered(out), next)
    }

    /// Lines that start Markdown outside the subset.
    private static func refuse(_ line: Substring, line number: Int) throws(HelpError) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // An indented list item (a nested list).
        if trimmed.count != line.count, marker(Substring(trimmed)) != nil {
            throw HelpError.outsideSubset(line: number)
        }
        let outside =
            trimmed.hasPrefix(">") || trimmed.hasPrefix("|") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ")
            || trimmed.hasPrefix("---") || trimmed.hasPrefix("***") || trimmed.hasPrefix("___")
        if outside { throw HelpError.outsideSubset(line: number) }
    }

    /// A line of inline Markdown: no HTML, no images, no emphasis but `**bold**`, no strikethrough,
    /// links only to https. Inside `code` anything goes.
    static func inline(_ text: Substring, line: Int) throws(HelpError) -> AttributedString {
        let source = String(text)
        if source.contains("![") { throw HelpError.outsideSubset(line: line) }
        // The text outside code spans, and outside link targets (which hold underscores and the like).
        var outside = ""
        var inCode = false
        for char in source {
            if char == "`" { inCode.toggle() } else if !inCode { outside.append(char) }
        }
        var previous: Character = " "
        for char in outside {
            if previous == "<", char.isLetter || "/!?".contains(char) { throw HelpError.outsideSubset(line: line) }
            previous = char
        }
        var rest = source[...]
        while let open = rest.range(of: "](") {
            let after = rest[open.upperBound...]
            guard let close = after.firstIndex(of: ")"), after[..<close].lowercased().hasPrefix("https://"),
                !after[..<close].contains(" ")
            else { throw HelpError.outsideSubset(line: line) }
            outside = outside.replacingOccurrences(of: String(after[..<close]), with: "")
            rest = after[close...]
        }
        try refuseEmphasis(outside, line: line)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
    }

    /// Emphasis other than `**bold**` (`*x*`, `_x_`) and `~~strikethrough~~` are outside the subset.
    private static func refuseEmphasis(_ text: String, line: Int) throws(HelpError) {
        if text.contains("~~") { throw HelpError.outsideSubset(line: line) }
        if text.replacingOccurrences(of: "**", with: "").contains("*") { throw HelpError.outsideSubset(line: line) }
        // An underscore opens emphasis at the start of a word; inside one (snake_case) it is text.
        var previous: Character?
        var chars = text.makeIterator()
        while let char = chars.next() {
            if char == "_", previous == nil || previous?.isWhitespace == true || previous == "(" {
                throw HelpError.outsideSubset(line: line)
            }
            previous = char
        }
    }
}
