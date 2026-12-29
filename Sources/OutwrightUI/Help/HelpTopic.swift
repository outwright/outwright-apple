// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// One help topic: a Markdown file with front matter (`id`, `title`) that a module keeps beside the
/// screens it explains, read into blocks the app draws itself.
public struct HelpTopic: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let blocks: [HelpBlock]

    public init(id: String, title: String, blocks: [HelpBlock]) {
        self.id = id
        self.title = title
        self.blocks = blocks
    }
}

/// What a topic is made of; the fixed subset of Markdown the help may use.
public enum HelpBlock: Hashable, Sendable {
    case heading(Int, AttributedString)
    case paragraph(AttributedString)
    case bullets([AttributedString])
    case numbered([AttributedString])
    case code(String)
}

/// Why a topic file was refused.
public enum HelpError: Error, Equatable {
    /// The file does not start with a `---` block.
    case noFrontMatter
    /// The front matter lacks, or has an unusable, `id` or `title`.
    case missing(String)
    /// The body uses Markdown the help does not take (HTML, images, tables, block quotes, other
    /// link schemes), at this line of the file.
    case outsideSubset(line: Int)
}

extension HelpTopic {
    /// The most lines a topic may have.
    static let maxLines = 5_000

    private static func isFence(_ line: Substring) -> Bool { line.trimmingCharacters(in: .whitespaces) == "---" }

    private static func isIDCharacter(_ char: Character) -> Bool {
        char.isASCII && (char.isLowercase || char.isNumber || char == "-")
    }

    /// A topic read from its file's text.
    public static func read(_ text: String) throws(HelpError) -> HelpTopic {
        try read(text, maxLines: maxLines)
    }

    /// The same, with the most lines a topic may have set (a test sets less).
    static func read(_ text: String, maxLines: Int) throws(HelpError) -> HelpTopic {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count <= maxLines else { throw HelpError.outsideSubset(line: maxLines) }
        guard let first = lines.first, Self.isFence(first),
            let end = lines.indices.dropFirst().first(where: { Self.isFence(lines[$0]) })
        else { throw HelpError.noFrontMatter }
        var fields: [String: String] = [:]
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            fields[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let id = fields["id"], !id.isEmpty, id.allSatisfy(Self.isIDCharacter)
        else { throw HelpError.missing("id") }
        guard let title = fields["title"], !title.isEmpty else { throw HelpError.missing("title") }
        let blocks = try HelpMarkdown.parse(Array(lines[(end + 1)...]), firstLine: end + 2)
        return HelpTopic(id: id, title: title, blocks: blocks)
    }

    /// Every topic file in a folder of the bundle, by file name; a file that is refused refuses all.
    public static func all(in bundle: Bundle, folder: String) throws(HelpError) -> [HelpTopic] {
        let urls = (bundle.urls(forResourcesWithExtension: "md", subdirectory: folder) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var topics: [HelpTopic] = []
        for url in urls {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw HelpError.noFrontMatter }
            topics.append(try read(text))
        }
        return topics
    }

    /// The topic with the id among the registered ones; nil when no module registers it.
    public static func topic(_ id: String, in topics: [HelpTopic]) -> HelpTopic? {
        topics.first { $0.id == id }
    }

    /// The blocks to draw under the title the screen already shows: without a leading `#` heading.
    public var bodyBlocks: [HelpBlock] {
        if case .heading(1, _)? = blocks.first { Array(blocks.dropFirst()) } else { blocks }
    }

    /// The text of the topic, for searching.
    var text: String {
        blocks.map { block in
            switch block {
            case .heading(_, let text), .paragraph(let text): String(text.characters)
            case .bullets(let items), .numbered(let items):
                items.map { String($0.characters) }.joined(separator: " ")
            case .code(let code): code
            }
        }.joined(separator: " ")
    }

    /// The topics whose title or text holds every word of the query; all of them for an empty one.
    public static func matching(_ query: String, in topics: [HelpTopic]) -> [HelpTopic] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return topics }
        return topics.filter { topic in
            let haystack = topic.title + " " + topic.text
            return words.allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
        }
    }
}
