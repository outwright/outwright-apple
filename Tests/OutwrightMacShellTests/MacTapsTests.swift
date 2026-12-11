// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightUI
import Testing

@testable import OutwrightMacShell

/// What a click on one of the daemon's notices opens on the Mac (the outwright: link it opens),
/// and in which window.
@Suite struct MacTapsTests {
    @Test func aNewMailLinkOpensItsMessage() throws {
        let link = try #require(URL(string: "outwright://message?account=a1&message=m7"))
        guard case .message(let request) = MacLink(url: link) else {
            Issue.record("not a message: \(String(describing: MacLink(url: link)))")
            return
        }
        #expect(request.message == "m7")
        #expect(request.account == "a1")
    }

    @Test func theSummarysLinkOpensItsAccountsInbox() throws {
        let link = try #require(URL(string: "outwright://message?account=a1"))
        guard case .message(let request) = MacLink(url: link) else {
            Issue.record("not a message")
            return
        }
        #expect(request.message == nil)
        #expect(request.account == "a1")
    }

    @Test func aReminderLinkOpensItsEvent() throws {
        let link = try #require(URL(string: "outwright://event?account=a1&calendar=c2&event=e3&occurrence=o4"))
        guard case .event(let request) = MacLink(url: link) else {
            Issue.record("not an event")
            return
        }
        #expect(request.event == "e3")
        #expect(request.occurrence == "o4")
    }

    @Test func anyOtherLinkOpensNothing() throws {
        for text in ["https://example.org/message?account=a1", "outwright://delete?account=a1", "outwright://event?account=a1",
                     "outwright://message", "file:///tmp/x.outwright-setup"] {
            let link = try #require(URL(string: text))
            #expect(MacLink(url: link) == nil, "\(text)")
        }
    }

    @Test func theSummaryOrNoWindowOpensTheMainWindow() {
        let message = MessageRequest(message: "m7", account: "a1")
        let summary = MessageRequest(message: nil, account: "a1")
        #expect(!MacAppDelegate.opensMainWindow(for: message, anyWindowVisible: true))
        #expect(MacAppDelegate.opensMainWindow(for: message, anyWindowVisible: false))
        #expect(MacAppDelegate.opensMainWindow(for: summary, anyWindowVisible: true))
    }

    @Test func eachWindowOpensInItsOwnScene() {
        let compose = UUID()
        let message = UUID()
        let scenes = MacWindowOpener.scenes([.compose(compose), .message(message)])
        #expect(scenes.map(\.scene) == [MacWindowID.compose, MacWindowID.message])
        #expect(scenes.map(\.value) == [compose, message])
    }
}
