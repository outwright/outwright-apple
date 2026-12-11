// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The app icon's badge (the engine's unread Inbox count, Focused only as the setting says) and a
/// new-mail notice tapped on the phone.
@MainActor @Suite struct BadgeAndNoticeTapTests {
    private actor Badges {
        var shown: [Int] = []
        func add(_ count: Int) { shown.append(count) }
    }

    @Test func theBadgeIsTheUnreadInboxCountAndTellsTheEngineAboutFocused() async throws {
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            await mail.add(anna)
            await mail.add(anna)
            await mail.add(anna, unread: false)
            await mail.add(anna, .archive)
        }
        let badges = Badges()
        world.app.setBadge = { await badges.add($0) }
        let defaults = freshDefaults()
        defaults.set(false, forKey: SettingsKeys.focusedInbox)
        world.app.showBadge(defaults: defaults)
        try await world.until { await badges.shown == [2] }
        #expect(await badges.shown == [2])
        let focused = await world.engine.settingsRequests.last { $0["key"]?.string == "focused" }
        #expect(focused?["value"]?.bool == false)
    }

    @Test func noBadgeIsCountedBeforeItIsShown() async throws {
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            await mail.add(anna)
        }
        let badges = Badges()
        world.app.setBadge = { await badges.add($0) }
        world.app.countBadge()
        // A count started would be this task: none was.
        await world.app.badgeWatch?.value
        #expect(await badges.shown.isEmpty)
        #expect(await world.commands("mail.unread_count").isEmpty)
    }

    /// A daemon answering with `unread` as the Inbox count.
    private func daemon(unread: Int) -> ScriptedEngine {
        ScriptedEngine { request, _ in
            request.command == "mail.unread_count"
                ? [ScriptedEngine.result(.object(["unread": .number(Double(unread))]))]
                : [ScriptedEngine.result()]
        }
    }

    /// The Mac's model on `first`, reaching the daemon again on `host` at once.
    private func macApp(_ first: ScriptedEngine, host: FakeEngineHost, badges: Badges) -> AppModel {
        let app = AppModel(client: AppModel.engineClient(first, name: "outwright-mac"), host: host)
        app.capabilities = .mac
        app.reconnectDelays = [.milliseconds(1)]
        app.setBadge = { await badges.add($0) }
        return app
    }

    /// A daemon not reached at launch: the badge is counted once it is (#135).
    @Test func theBadgeIsCountedWhenTheDaemonIsReachedAfterAFailedStart() async throws {
        let gone = ScriptedEngine()
        await gone.close()
        let badges = Badges()
        let app = macApp(gone, host: FakeEngineHost(connections: [daemon(unread: 4)]), badges: badges)
        await app.startEngine()
        app.showBadge(defaults: freshDefaults())
        try await waitUntilAsync("the badge counted") { await !badges.shown.isEmpty }
        #expect(await badges.shown == [4])
    }

    /// A daemon restarted: the badge is counted again on the one reached (#135).
    @Test func theBadgeIsCountedAgainWhenARestartedDaemonIsReached() async throws {
        let first = daemon(unread: 2)
        let badges = Badges()
        let app = macApp(first, host: FakeEngineHost(connections: [daemon(unread: 5)]), badges: badges)
        await app.startEngine()
        app.showBadge(defaults: freshDefaults())
        try await waitUntilAsync("the first daemon's badge") { await badges.shown == [2] }
        await first.close()
        await app.refresh()
        try await waitUntilAsync("the restarted daemon's badge") { await badges.shown.count >= 2 }
        #expect(await badges.shown == [2, 5])
    }

    /// On the phone a tapped notice opens its message on the Mail tab; the summary of many opens its
    /// account's Inbox, the account named in any case.
    @Test func aTappedNoticeOpensItsMessageOrItsAccountsInbox() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            await mail.add(anna)
        }
        let app = world.app
        app.selectedTab = .calendar
        app.isDrawerOpen = true
        app.showMessage(MessageRequest(message: nil, account: anna.uppercased()))
        #expect(app.selectedTab == .mail)
        #expect(!app.isDrawerOpen)
        #expect(app.scope == .folder(await world.mail.folder(anna, .inbox)))
        #expect(app.messageWindows.isEmpty)

        app.showMessage(MessageRequest(message: nil, account: "nobody"))
        #expect(app.scope == .folder(await world.mail.folder(anna, .inbox)))
    }
}
