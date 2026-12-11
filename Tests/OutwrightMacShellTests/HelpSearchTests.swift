// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

/// The Help menu's search: which topics it finds, and what choosing one does.
@MainActor @Suite struct HelpSearchTests {
    static func topics() throws(HelpError) -> [HelpTopic] {
        [
            try HelpTopic.read("---\nid: keys\ntitle: Your key\n---\nSenders find your key by WKD."),
            try HelpTopic.read("---\nid: trust\ntitle: Trusting a key\n---\nVerify the fingerprint."),
        ]
    }

    @Test func searchFindsTopicsByTitleAndText() throws {
        let search = HelpSearch(topics: try Self.topics()) { _ in }
        #expect(search.matches("trusting") == ["trust"])
        #expect(search.matches("wkd") == ["keys"])
        #expect(Set(search.matches("key")) == ["keys", "trust"])
        #expect(search.matches("   ").isEmpty)
        #expect(search.matches("absent").isEmpty)
        #expect(search.localizedTitles(forItem: "keys") == ["Your key"])
        #expect(search.localizedTitles(forItem: "gone").isEmpty)
        var found: [String] = []
        search.searchForItems(withSearch: "key", resultLimit: 1) { found = $0.compactMap { $0 as? String } }
        #expect(found.count == 1)
    }

    @Test func choosingAResultOpensItsTopic() throws {
        var opened: [String] = []
        let search = HelpSearch(topics: try Self.topics()) { opened.append($0) }
        search.choose("trust")
        search.choose("unknown")
        #expect(opened == ["trust"])
    }

    @Test func noTopicsNoMatches() {
        let search = HelpSearch(topics: []) { _ in Issue.record("opened") }
        #expect(search.matches("key").isEmpty)
        search.choose("keys")
    }
}
