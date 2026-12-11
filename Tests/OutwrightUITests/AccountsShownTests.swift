// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// What the screens show of the accounts: the default account in Settings, All inboxes' unread
/// count, and the account colours in a list that mixes accounts.
@MainActor @Suite struct AccountsShownTests {
    @Test func theDefaultAccountIsTheOneKeptElseTheFirst() async throws {
        var ids: [String] = []
        let world = try await MailWorld.make { mail in
            ids = [await mail.addAccount("anna@example.org"), await mail.addAccount("bo@example.org")]
        }
        let app = world.app
        #expect(app.shownDefaultAccount(ids[1].uppercased()) == ids[1])
        #expect(app.shownDefaultAccount("") == ids[0])
        #expect(app.shownDefaultAccount("gone") == ids[0])
        #expect(AppModel().shownDefaultAccount(ids[1]).isEmpty)
    }

    /// Every account's Inbox, an Inbox that is also a favourite counted once.
    @Test func allInboxesCountsEachInboxOnce() async throws {
        var inboxes: [String] = []
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            let bo = await mail.addAccount("bo@example.org")
            await mail.add(anna)
            await mail.add(anna)
            await mail.add(bo)
            await mail.add(bo, .archive)
            await mail.add(anna, unread: false)
            inboxes = [await mail.folder(anna, .inbox)]
        }
        let model = DrawerModel(app: world.app, selected: nil)
        #expect(model.inboxUnread == 3)
        await model.setFavorites(Set(inboxes))
        #expect(model.sections.first?.kind == .favorites)
        #expect(model.inboxUnread == 3)
    }

    @Test func accountColoursShowOnlyWhereAccountsMix() async throws {
        var inbox = ""
        let one = try await MailWorld.make { mail in _ = await mail.addAccount("anna@example.org") }
        let two = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            _ = await mail.addAccount("bo@example.org")
            inbox = await mail.folder(anna, .inbox)
        }
        let defaults = freshDefaults()
        #expect(!InboxModel(app: one.app, scope: .allAccounts, defaults: defaults).showsAccountColors)
        #expect(InboxModel(app: two.app, scope: .allAccounts, defaults: defaults).showsAccountColors)
        #expect(!InboxModel(app: two.app, scope: .folder(inbox), defaults: defaults).showsAccountColors)
    }
}
