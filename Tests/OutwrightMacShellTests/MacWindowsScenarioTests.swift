// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AppKit
import Foundation
import OutwrightClient
import OutwrightClientFakes

import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

/// The menu bar's items, the windows they open, what a click on a notice opens, and the Help search.
@MainActor
@Suite struct MacWindowsScenarioTests {
    final class Opened {
        var windows: [(scene: String, value: UUID)] = []
    }

    final class Performed {
        var commands: [MailCommand] = []
    }

    final class Mains {
        var opened = 0
    }

    func target(_ actions: MailActions, _ performed: Performed) -> MailCommandTarget {
        MailCommandTarget(actions: actions) { performed.commands.append($0) }
    }

    /// A conversation of one message in front.
    var oneMessage: MailActions {
        MailActions(selection: MailSelection(conversation: [
            MailRow(
                id: "m1", thread: "t1", account: "a1", folder: "inbox", date: Date(timeIntervalSince1970: 1_800_000_000),
                from: MailAddress(email: "anna@example.org"), unread: false)
        ]))
    }

    static func topics() throws(HelpError) -> [HelpTopic] {
        [
            try HelpTopic.read("---\nid: keys\ntitle: Your key\n---\nSenders find your key by WKD."),
            try HelpTopic.read("---\nid: trust\ntitle: Trusting a key\n---\nVerify the fingerprint.")
        ]
    }

    @Test(.scenario) func menuWindowsTapsAndHelp() async throws {
        try await step("new message opens its window once, a second New Message its own, a message window its scene") {
            let app = AppModel.mac()
            let opened = Opened()
            MacMenu.newMessage(app) { opened.windows.append(($0, $1)) }
            #expect(opened.windows.map(\.scene) == [MacWindowID.compose])
            #expect(opened.windows.map(\.value) == app.composeWindows.map(\.id))
            // A window already opened is not opened again; a second New Message opens its own.
            MacWindowOpener.open(app) { opened.windows.append(($0, $1)) }
            #expect(opened.windows.count == 1)
            MacMenu.newMessage(app) { opened.windows.append(($0, $1)) }
            #expect(opened.windows.count == 2)
            #expect(Set(opened.windows.map(\.value)).count == 2)
            // A mailto link opens its compose window at once, with no window of the app open to do it.
            MacMenu.mailto("mailto:anna@example.org", app) { opened.windows.append(($0, $1)) }
            #expect(opened.windows.count == 3 && opened.windows.last?.scene == MacWindowID.compose)
            #expect(app.composeWindows.last?.kind == .mailto("mailto:anna@example.org"))

            app.openMessageWindow("m1")
            MacWindowOpener.open(app) { opened.windows.append(($0, $1)) }
            #expect(opened.windows.map(\.scene).last == MacWindowID.message)

            let compose = UUID()
            let message = UUID()
            let scenes = MacWindowOpener.scenes([.compose(compose), .message(message)])
            #expect(scenes.map(\.scene) == [MacWindowID.compose, MacWindowID.message])
            #expect(scenes.map(\.value) == [compose, message])
        }

        try await step("delete goes to the conversation unless the key was the text's, an item is enabled only where it is allowed") {
            let performed = Performed()
            let mail = target(oneMessage, performed)
            // ⌘⌫ while typing: the text's (the key routing itself is MacMenuKeysTests').
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
            window.contentView = text
            let key = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
                charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)
            MacMenu.delete(mail, event: key, responder: text)
            #expect(performed.commands.isEmpty)
            // Chosen with the pointer.
            MacMenu.delete(mail, event: nil, responder: text)
            #expect(performed.commands == [.delete])
            // With no conversation in front nothing happens.
            MacMenu.delete(nil, event: nil, responder: nil)
            #expect(performed.commands == [.delete])

            #expect(MacMenu.isEnabled(.reply, in: mail))
            #expect(!MacMenu.isEnabled(.markRead, in: mail))
            #expect(!MacMenu.isEnabled(.reply, in: nil))
        }

        try await step("a clicked summary opens the main window and its inbox, a clicked message a window of its own") {
            let app = AppModel.mac()
            app.selectedTab = .calendar
            let mains = Mains()
            MacAppDelegate.open(MessageRequest(message: nil, account: "a1"), in: app, anyWindowVisible: true) {
                mains.opened += 1
            }
            #expect(mains.opened == 1)
            #expect(app.selectedTab == .mail)

            let message = MessageRequest(message: "m7", account: "a1")
            MacAppDelegate.open(message, in: app, anyWindowVisible: true) { mains.opened += 1 }
            #expect(mains.opened == 1)
            #expect(app.messageWindows.map(\.message) == ["m7"])
            MacAppDelegate.open(MessageRequest(message: "m8", account: "a1"), in: app, anyWindowVisible: false) {
                mains.opened += 1
            }
            #expect(mains.opened == 2)
            #expect(!MacAppDelegate.opensMainWindow(for: message, anyWindowVisible: true))
            #expect(MacAppDelegate.opensMainWindow(for: message, anyWindowVisible: false))
            #expect(MacAppDelegate.opensMainWindow(for: MessageRequest(message: nil, account: "a1"), anyWindowVisible: true))
        }

        try await step("a new-mail link opens its message, the summary's its inbox, a reminder its event, any other nothing") {
            let link = try #require(URL(string: "outwright://message?account=a1&message=m7"))
            guard case .message(let request) = MacLink(url: link) else {
                Issue.record("not a message: \(String(describing: MacLink(url: link)))")
                return
            }
            #expect(request.message == "m7" && request.account == "a1")

            let summary = try #require(URL(string: "outwright://message?account=a1"))
            guard case .message(let inbox) = MacLink(url: summary) else {
                Issue.record("not a message")
                return
            }
            #expect(inbox.message == nil && inbox.account == "a1")

            let reminder = try #require(URL(string: "outwright://event?account=a1&calendar=c2&event=e3&occurrence=o4"))
            guard case .event(let event) = MacLink(url: reminder) else {
                Issue.record("not an event")
                return
            }
            #expect(event.event == "e3" && event.occurrence == "o4")

            let mail = try #require(URL(string: "mailto:anna@example.org?subject=Hi"))
            #expect(MacLink(url: mail) == .compose(mailto: "mailto:anna@example.org?subject=Hi"), "a mailto link opens compose")
            #expect(MacLink(url: try #require(URL(string: "MAILTO:bo@example.org"))) == .compose(mailto: "MAILTO:bo@example.org"))

            for text in [
                "https://example.org/message?account=a1", "outwright://delete?account=a1", "outwright://event?account=a1",
                "outwright://message", "file:///tmp/x.outwright-setup"
            ] {
                #expect(MacLink(url: try #require(URL(string: text))) == nil, "\(text)")
            }
        }

        try await step("help search finds topics by title and text, choosing a result opens its topic, no topics no matches") {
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

            var opened: [String] = []
            let choosing = HelpSearch(topics: try Self.topics()) { opened.append($0) }
            choosing.choose("trust")
            choosing.choose("unknown")
            #expect(opened == ["trust"])

            let empty = HelpSearch(topics: []) { _ in Issue.record("opened") }
            #expect(empty.matches("key").isEmpty)
            empty.choose("keys")
        }
    }
}
