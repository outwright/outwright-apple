// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// The help system: a topic read from its Markdown, what the subset refuses, search, and when the
/// build shows Help at all.
@MainActor @Suite struct HelpTests {
    static let topic = """
        ---
        id: the-key
        title: Your key
        ---
        # Your key

        A paragraph with **bold**, `code` and a
        second line.

        - one
        - two

        1. first
        2. second

        ```
        openpgpkey.example.org.
        ```

        [More](https://outwright.app/help/the-key)
        """

    @Test func aTopicReadsItsIdTitleAndBlocks() throws {
        let topic = try HelpTopic.read(Self.topic)
        #expect(topic.id == "the-key")
        #expect(topic.title == "Your key")
        #expect(topic.blocks.count == 6)
        guard case .heading(let level, let heading) = topic.blocks[0] else { Issue.record("no heading"); return }
        #expect(level == 1 && String(heading.characters) == "Your key")
        guard case .paragraph(let text) = topic.blocks[1] else { Issue.record("no paragraph"); return }
        #expect(String(text.characters) == "A paragraph with bold, code and a second line.")
        #expect(topic.blocks[2] == .bullets([AttributedString("one"), AttributedString("two")]))
        #expect(topic.blocks[3] == .numbered([AttributedString("first"), AttributedString("second")]))
        #expect(topic.blocks[4] == .code("openpgpkey.example.org."))
    }

    @Test func aTopicWithoutFrontMatterIsRefused() {
        #expect(throws: HelpError.noFrontMatter) { try HelpTopic.read("# Just text\n") }
        #expect(throws: HelpError.noFrontMatter) { try HelpTopic.read("---\nid: a\ntitle: A\n") }
        #expect(throws: HelpError.missing("id")) { try HelpTopic.read("---\ntitle: A\n---\ntext") }
        #expect(throws: HelpError.missing("id")) { try HelpTopic.read("---\nid: Not Valid\ntitle: A\n---\ntext") }
        #expect(throws: HelpError.missing("title")) { try HelpTopic.read("---\nid: a\n---\ntext") }
    }

    @Test func aTopicOutsideTheSubsetIsRefused() {
        func body(_ text: String) -> String { "---\nid: a\ntitle: A\n---\n" + text }
        for outside in [
            "<img src=\"x\">", "Some <b>html</b> inside", "![a picture](https://example.org/a.png)",
            "| a | b |\n|---|---|", "> a quote", "[x](javascript:alert(1))", "[x](http://example.org)",
            "[x](mailto:a@example.org)", "#### Too deep", "```\nnever closed", "* star list", "---",
        ] {
            #expect(throws: HelpError.self, "\(outside)") { try HelpTopic.read(body(outside)) }
        }
        #expect(throws: HelpError.outsideSubset(line: 7)) { try HelpTopic.read(body("fine\n\n<div>")) }
        let hostile = body(String(repeating: "x\n", count: HelpTopic.maxLines + 1))
        #expect(throws: HelpError.self) { try HelpTopic.read(hostile) }
    }

    @Test func aLinkToTheSiteStaysALink() throws {
        let topic = try HelpTopic.read(Self.topic)
        guard case .paragraph(let text) = topic.blocks[5] else { Issue.record("no paragraph"); return }
        let links = text.runs.compactMap(\.link)
        #expect(links == [URL(string: "https://outwright.app/help/the-key")])
    }

    @Test func searchFindsATopicByItsText() throws {
        let key = try HelpTopic.read(Self.topic)
        let other = try HelpTopic.read("---\nid: other\ntitle: Something else\n---\nNothing here about it.")
        #expect(HelpTopic.matching("openpgpkey", in: [key, other]).map(\.id) == ["the-key"])
        #expect(HelpTopic.matching("YOUR KEY bold", in: [key, other]).map(\.id) == ["the-key"])
        #expect(HelpTopic.matching("else", in: [key, other]).map(\.id) == ["other"])
        #expect(HelpTopic.matching("  ", in: [key, other]).count == 2)
        #expect(HelpTopic.matching("absent", in: [key, other]).isEmpty)
    }

    @Test func settingsShowsHelpOnlyWithTopics() throws {
        var modules = Modules()
        #expect(!modules.hasHelp)
        modules.helpTopics = [try HelpTopic.read(Self.topic)]
        #expect(modules.hasHelp)
    }

    @Test func aLinkToAnUnknownTopicShowsNothing() throws {
        let topics = [try HelpTopic.read(Self.topic)]
        #expect(HelpTopic.topic("the-key", in: topics)?.title == "Your key")
        #expect(HelpTopic.topic("missing", in: topics) == nil)
        #expect(HelpTopic.topic("the-key", in: []) == nil)
    }

    private func body(_ text: String) -> String { "---\nid: a\ntitle: A\n---\n" + text }

    /// Emphasis other than bold, strikethrough, nested lists and indented code are outside the subset.
    @Test func moreMarkdownOutsideTheSubsetIsRefused() {
        for outside in [
            "*italic*", "some _italic_ text", "_leading_", "~~strike~~", "- a\n  - nested", "  - indented item",
            "  1. indented number", "    indented code", "\tindented code",
        ] {
            #expect(throws: HelpError.self, "\(outside)") { try HelpTopic.read(body(outside)) }
        }
    }

    /// Bold and code stay, snake_case and URLs with underscores are text, and anything is fine inside code.
    @Test func whatTheSubsetAllowsIsAccepted() throws {
        for fine in [
            "**bold** and `code`", "a word_with_underscores", "[x](https://example.org/a_b_c)",
            "`<div>` and `a*b*` and `_x_` and `~~y~~`", "- item with `<b>`",
        ] {
            _ = try HelpTopic.read(body(fine))
        }
        let topic = try HelpTopic.read(body("A `<div>` tag."))
        guard case .paragraph(let text) = topic.blocks[0] else { Issue.record("no paragraph"); return }
        #expect(String(text.characters) == "A <div> tag.")
    }

    /// The screen shows the title itself, so a leading heading is not drawn again.
    @Test func theLeadingHeadingIsNotDrawnTwice() throws {
        let topic = try HelpTopic.read(Self.topic)
        #expect(topic.blocks.count == 6)
        #expect(topic.bodyBlocks.count == 5)
        if case .heading = topic.bodyBlocks[0] { Issue.record("the heading is still there") }
        let sub = try HelpTopic.read(body("Intro\n\n# Later heading"))
        #expect(sub.bodyBlocks.count == 2)
        let second = try HelpTopic.read(body("## Not the title\n\ntext"))
        #expect(second.bodyBlocks.count == 2)
    }
}
