// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

/// The menu bar's items, the windows they open and what a clicked notification shows.
@MainActor @Suite struct MacMenuTests {
    final class Opened {
        var windows: [(scene: String, value: UUID)] = []
    }

    @Test func newMessageOpensItsWindowOnce() {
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
    }

    @Test func aMessageWindowOpensInItsScene() {
        let app = AppModel.mac()
        let opened = Opened()
        app.openMessageWindow("m1")
        MacWindowOpener.open(app) { opened.windows.append(($0, $1)) }
        #expect(opened.windows.map(\.scene) == [MacWindowID.message])
    }

    final class Performed {
        var commands: [MailCommand] = []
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

    @Test func deleteGoesToTheConversationUnlessTheKeyWasTheTexts() {
        let performed = Performed()
        let mail = target(oneMessage, performed)
        MacMenu.delete(mail, keyBelongsToText: true)
        #expect(performed.commands.isEmpty)
        MacMenu.delete(mail, keyBelongsToText: false)
        #expect(performed.commands == [.delete])
        // With no conversation in front nothing happens.
        MacMenu.delete(nil, keyBelongsToText: false)
        #expect(performed.commands == [.delete])
    }

    @Test func anItemIsEnabledOnlyForAConversationThatAllowsIt() {
        let mail = target(oneMessage, Performed())
        #expect(MacMenu.isEnabled(.reply, in: mail))
        #expect(!MacMenu.isEnabled(.markRead, in: mail))
        #expect(!MacMenu.isEnabled(.reply, in: nil))
    }

    final class Mains {
        var opened = 0
    }

    @Test func aClickedSummaryOpensTheMainWindowAndItsInbox() {
        let app = AppModel.mac()
        app.selectedTab = .calendar
        let mains = Mains()
        MacAppDelegate.open(MessageRequest(message: nil, account: "a1"), in: app, anyWindowVisible: true) {
            mains.opened += 1
        }
        #expect(mains.opened == 1)
        #expect(app.selectedTab == .mail)
    }

    @Test func aClickedMessageOpensInAWindowOfItsOwn() {
        let app = AppModel.mac()
        let mains = Mains()
        MacAppDelegate.open(MessageRequest(message: "m7", account: "a1"), in: app, anyWindowVisible: true) {
            mains.opened += 1
        }
        #expect(mains.opened == 0)
        #expect(app.messageWindows.map(\.message) == ["m7"])
        MacAppDelegate.open(MessageRequest(message: "m8", account: "a1"), in: app, anyWindowVisible: false) {
            mains.opened += 1
        }
        #expect(mains.opened == 1)
    }
}
