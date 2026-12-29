// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

@MainActor private final class TestHelpItem: HelpItem {
    let id: String
    let title: String
    var isShown: Bool

    init(_ id: String, title: String = "Item", shown: Bool = true) {
        self.id = id
        self.title = title
        isShown = shown
    }

    func content(app: AppModel, close: @escaping () -> Void) -> AnyView { AnyView(EmptyView()) }
}

/// Help and Licences as Settings shows them: a topic read from its Markdown subset, what the subset
/// refuses, search, the items a module offers, the topics every build carries, and the licence texts.
@MainActor @Suite struct HelpScenarioTests {
    private static let topic = """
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

    private func body(_ text: String) -> String { "---\nid: a\ntitle: A\n---\n" + text }

    @Test(.scenario) func helpAsTheOwnerFindsAndReadsIt() async throws {
        let key = try HelpTopic.read(Self.topic)

        try await step("a topic reads its id, title and blocks, a link to the site stays a link, and the leading heading is not drawn twice") {
            #expect(key.id == "the-key" && key.title == "Your key" && key.blocks.count == 6)
            guard case .heading(let level, let heading) = key.blocks[0] else { Issue.record("no heading"); return }
            #expect(level == 1 && String(heading.characters) == "Your key")
            guard case .paragraph(let text) = key.blocks[1] else { Issue.record("no paragraph"); return }
            #expect(String(text.characters) == "A paragraph with bold, code and a second line.")
            #expect(key.blocks[2] == .bullets([AttributedString("one"), AttributedString("two")]))
            #expect(key.blocks[3] == .numbered([AttributedString("first"), AttributedString("second")]))
            #expect(key.blocks[4] == .code("openpgpkey.example.org."))
            guard case .paragraph(let link) = key.blocks[5] else { Issue.record("no link paragraph"); return }
            #expect(link.runs.compactMap(\.link) == [URL(string: "https://outwright.app/help/the-key")])
            #expect(key.bodyBlocks.count == 5)
            if case .heading = key.bodyBlocks[0] { Issue.record("the heading is still there") }
            let later = try HelpTopic.read(body("Intro\n\n# Later heading"))
            let second = try HelpTopic.read(body("## Not the title\n\ntext"))
            #expect(later.bodyBlocks.count == 2 && second.bodyBlocks.count == 2)
        }
        try await step("each short help paragraph reads in Swedish on a Swedish device") {
            let swedish = Locale(identifier: "sv")
            for text in ShortHelp.backupFileTexts + ShortHelp.passphraseTexts {
                #expect(L10n.string(text, locale: swedish) != text, "not in Swedish: \(text.prefix(40))")
            }
        }
        try await step("a topic without its front matter, id or title is refused") {
            #expect(throws: HelpError.noFrontMatter) { try HelpTopic.read("# Just text\n") }
            #expect(throws: HelpError.noFrontMatter) { try HelpTopic.read("---\nid: a\ntitle: A\n") }
            #expect(throws: HelpError.missing("id")) { try HelpTopic.read("---\ntitle: A\n---\ntext") }
            #expect(throws: HelpError.missing("id")) { try HelpTopic.read("---\nid: Not Valid\ntitle: A\n---\ntext") }
            #expect(throws: HelpError.missing("title")) { try HelpTopic.read("---\nid: a\n---\ntext") }
        }
        try await step("what is outside the Markdown subset is refused, a topic of too many lines too") {
            for outside in [
                "<img src=\"x\">", "Some <b>html</b> inside", "![a picture](https://example.org/a.png)", "| a | b |\n|---|---|",
                "> a quote", "[x](javascript:alert(1))", "[x](http://example.org)", "[x](mailto:a@example.org)", "#### Too deep",
                "```\nnever closed", "* star list", "---", "*italic*", "some _italic_ text", "~~strike~~", "- a\n  - nested",
                "  1. indented number", "    indented code", "\tindented code"
            ] {
                #expect(throws: HelpError.self, "\(outside)") { try HelpTopic.read(body(outside)) }
            }
            #expect(throws: HelpError.outsideSubset(line: 7)) { try HelpTopic.read(body("fine\n\n<div>")) }
            let long = body(String(repeating: "x\n", count: 4))
            #expect(throws: HelpError.outsideSubset(line: 6)) { try HelpTopic.read(long, maxLines: 6) }
            _ = try HelpTopic.read(long)
        }
        try await step("what the subset allows is accepted: snake_case, underscores in links, anything inside code") {
            for fine in [
                "**bold** and `code`", "a word_with_underscores", "[x](https://example.org/a_b_c)",
                "`<div>` and `a*b*` and `_x_` and `~~y~~`", "- item with `<b>`"
            ] {
                _ = try HelpTopic.read(body(fine))
            }
            let tag = try HelpTopic.read(body("A `<div>` tag."))
            guard case .paragraph(let text) = tag.blocks[0] else { Issue.record("no paragraph"); return }
            #expect(String(text.characters) == "A <div> tag.")
        }
        try await step("search finds a topic by its text, an unknown topic shows nothing, and Help shows only with topics") {
            let other = try HelpTopic.read("---\nid: other\ntitle: Something else\n---\nNothing here about it.")
            #expect(HelpTopic.matching("openpgpkey", in: [key, other]).map(\.id) == ["the-key"])
            #expect(HelpTopic.matching("YOUR KEY bold", in: [key, other]).map(\.id) == ["the-key"])
            #expect(HelpTopic.matching("else", in: [key, other]).map(\.id) == ["other"])
            #expect(HelpTopic.matching("  ", in: [key, other]).count == 2 && HelpTopic.matching("absent", in: [key, other]).isEmpty)
            #expect(HelpTopic.topic("the-key", in: [key])?.title == "Your key")
            #expect(HelpTopic.topic("missing", in: [key]) == nil && HelpTopic.topic("the-key", in: []) == nil)
            var modules = Modules()
            #expect(!modules.hasHelp)
            modules.helpTopics = [key]
            #expect(modules.hasHelp)
        }
        try await step("a registered item is found by its id, and only the items shown now are offered") {
            var modules = Modules()
            let later = TestHelpItem("later", shown: false)
            modules.helpItems = [TestHelpItem("first", title: "First"), later, TestHelpItem("last")]
            #expect(modules.helpItem(id: "first")?.title == "First" && modules.helpItem(id: "third") == nil)
            #expect(modules.shownHelpItems.map(\.id) == ["first", "last"])
            later.isShown = true
            #expect(modules.shownHelpItems.map(\.id) == ["first", "later", "last"])
        }
        try await step("every topic the app names is in the bundle with something to show, and a composition that registers them shows Help") {
            let topics = try AppHelp.readTopics()
            for named in AppTopic.allCases {
                let found = HelpTopic.topic(named.rawValue, in: topics)
                #expect(found?.blocks.isEmpty == false, "\(named.rawValue)")
            }
            #expect(Set(topics.map(\.id)) == Set(AppTopic.allCases.map(\.rawValue)))
            var modules = Modules()
            modules.helpTopics += AppHelp.topics()
            #expect(modules.hasHelp)
            for named in AppTopic.allCases { #expect(HelpTopic.topic(named.rawValue, in: modules.helpTopics) != nil) }
        }
        try await step("the licences page has every text the bundle carries, and a module's texts are shown with the app's once") {
            let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Sources/OutwrightUI/Resources/Licenses")
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".txt") }
            let own = AppLicenses.all()
            #expect(own.count == files.count && own.allSatisfy { !$0.text.isEmpty })
            let shared = try #require(own.first)
            let shown = AppLicenses.all(adding: [LicenceText(name: "zz-module-MIT", text: "module"), shared]).map(\.name)
            #expect(shown.filter { $0 == "zz-module-MIT" }.count == 1 && shown.filter { $0 == shared.name }.count == 1)
            #expect(shown.count == own.count + 1 && shown == shown.sorted())
        }
    }
}
