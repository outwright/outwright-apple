// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// The message shown beside the list on a wide phone, as the list changes under it.
@MainActor @Suite struct InboxSelectionTests {
    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "selection-\(UUID().uuidString)"))
    }

    /// Three messages, newest first in the list: `first`, `middle`, `last`; `middle` unread.
    private struct Three {
        let world: MailWorld
        let account: String
        let first: String
        let middle: String
        let last: String

        @MainActor init() async throws {
            var ids: [String] = []
            var account = ""
            world = try await MailWorld.make { mail in
                account = await mail.addAccount("anna@example.org")
                ids.append(await mail.add(account, unread: false))
                ids.append(await mail.add(account))
                ids.append(await mail.add(account, unread: false))
            }
            self.account = account
            (last, middle, first) = (ids[0], ids[1], ids[2])
        }
    }

    private func model(_ three: Three) async throws -> InboxModel {
        let model = InboxModel(app: three.world.app, scope: .allAccounts, defaults: try defaults())
        await model.settled()
        return model
    }

    @Test func deletingTheSelectedMessageSelectsTheNext() async throws {
        let three = try await Three()
        let model = try await model(three)
        model.selected = three.middle
        model.swipe(.trailing, on: three.middle)
        await model.settled()
        #expect(model.selected == three.last)
    }

    @Test func deletingTheLastSelectsThePrevious() async throws {
        let three = try await Three()
        let model = try await model(three)
        model.selected = three.last
        model.swipe(.trailing, on: three.last)
        await model.settled()
        #expect(model.selected == three.middle)
    }

    @Test func selectAllThenArchiveMovesEveryRow() async throws {
        let three = try await Three()
        let bert = await three.world.mail.addAccount("bert@example.org")
        let fourth = await three.world.mail.add(bert)
        let model = try await model(three)
        model.beginSelecting(three.middle)
        #expect(model.selection == [three.middle])
        model.selectAll()
        #expect(model.selection == [three.first, three.middle, three.last, fourth])
        model.archiveSelected()
        await model.settled()
        #expect(model.selection.isEmpty)
        #expect(model.sections.isEmpty)
        await model.pending.commit()
        let mail = three.world.mail
        for id in [three.first, three.middle, three.last] {
            #expect(await mail.message(id)?.folder == mail.folder(three.account, .archive))
        }
        #expect(await mail.message(fourth)?.folder == mail.folder(bert, .archive))
    }

    @Test func reportingTheSelectionAsPhishingMovesItToJunk() async throws {
        let three = try await Three()
        let model = try await model(three)
        model.beginSelecting(three.middle)
        model.reportSelected(.phishing)
        await model.settled()
        #expect(model.selection.isEmpty)
        #expect(!model.isSelecting)
        await model.pending.commit()
        let sent = try #require(await three.world.commands("mail.report").last)
        #expect(sent.params["phishing"] == "yes")
        #expect(await three.world.mail.message(three.middle)?.folder == three.world.mail.folder(three.account, .junk))
    }

    @Test func aFilterThatHidesTheSelectionMovesIt() async throws {
        let three = try await Three()
        let model = try await model(three)
        model.selected = three.first
        model.filter = .unread
        await model.settled()
        #expect(model.selected == three.middle)
    }

    @Test func changingScopeClearsTheSelection() async throws {
        let three = try await Three()
        let model = try await model(three)
        model.selected = three.first
        model.scope = .folder(await three.world.mail.folder(three.account, .inbox))
        #expect(model.selected == nil)
    }

    @Test func readingUnderTheUnreadFilterKeepsTheMessageShown() async throws {
        let three = try await Three()
        await three.world.mail.setUnread(three.first, true)
        let model = try await model(three)
        model.filter = .unread
        await model.settled()
        model.selected = three.first
        // Opening it marks it read: it stays in the list and selected, and nothing else is opened.
        await three.world.mail.setUnread(three.first, false)
        model.reload()
        await model.settled()
        #expect(model.selected == three.first)
        #expect(model.shows(three.first))
    }

    @Test func aReplyInTheOpenConversationKeepsIt() async throws {
        var account = ""
        var open = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            await mail.add(account, thread: "b")
            open = await mail.add(account, thread: "a")
        }
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: try defaults())
        await model.settled()
        model.selected = open
        let reply = await world.mail.add(account, thread: "a")
        model.reload()
        await model.settled()
        #expect(model.selected == reply)
    }

    @Test func aNewMessageKeepsTheSelection() async throws {
        let three = try await Three()
        let model = try await model(three)
        model.selected = three.middle
        await three.world.mail.add(three.account)
        model.reload()
        await model.settled()
        #expect(model.selected == three.middle)
    }
}

/// A message kept in a filtered list while it is read goes when the owner changes where it belongs,
/// and when another message is opened.
@MainActor @Suite struct KeptMessageTests {
    /// Two unread Inbox messages, under the Unread filter with Focused shown, `open` read and kept.
    @MainActor private struct Kept {
        let world: MailWorld
        let account: String
        let open: String
        let next: String
        let model: InboxModel

        init() async throws {
            var account = ""
            var ids: [String] = []
            world = try await MailWorld.make { mail in
                account = await mail.addAccount("anna@example.org")
                ids.append(await mail.add(account, from: "cia@example.org"))
                ids.append(await mail.add(account))
            }
            self.account = account
            (next, open) = (ids[0], ids[1])
            let defaults = try #require(UserDefaults(suiteName: "kept-\(UUID().uuidString)"))
            model = InboxModel(app: world.app, scope: .allAccounts, defaults: defaults)
            model.filter = .unread
            await model.settled()
            model.selected = open
            await world.mail.setUnread(open, false)
            model.reload()
            await model.settled()
        }
    }

    @Test func theKeptMessageStaysAcrossReloads() async throws {
        let kept = try await Kept()
        kept.model.reload()
        await kept.model.settled()
        #expect(kept.model.shows(kept.open))
        #expect(kept.model.selected == kept.open)
    }

    @Test func movingTheKeptMessageToAnotherFolderDropsIt() async throws {
        let kept = try await Kept()
        await kept.world.mail.moveTo(kept.open, folder: await kept.world.mail.folder(kept.account, .archive))
        kept.model.reload()
        await kept.model.settled()
        #expect(!kept.model.shows(kept.open))
        #expect(kept.model.selected == kept.next)
    }

    @Test func movingTheKeptMessageToOtherDropsIt() async throws {
        let kept = try await Kept()
        await kept.world.mail.setFocus(kept.open, .other)
        kept.model.reload()
        await kept.model.settled()
        #expect(!kept.model.shows(kept.open))
        #expect(kept.model.selected == kept.next)
    }

    @Test func openingAnotherMessageDropsTheKeptOne() async throws {
        let kept = try await Kept()
        kept.model.selected = kept.next
        kept.model.reload()
        await kept.model.settled()
        #expect(!kept.model.shows(kept.open))
    }
}
