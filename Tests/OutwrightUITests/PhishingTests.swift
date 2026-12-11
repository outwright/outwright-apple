// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// A message marked phishing: its warning, Not phishing, and the warning on its links.
@MainActor @Suite struct PhishingTests {
    /// Three messages of one conversation in the Inbox, the middle one marked phishing.
    private func middleMarked() async throws -> (MailWorld, [String]) {
        var ids: [String] = []
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            for index in 0..<3 {
                let id = await mail.add(account, subject: "Hej", thread: "t")
                await mail.setBody(id, FakeMailEngine.Body(text: "text \(index)", phishing: index == 1))
                ids.append(id)
            }
        }
        return (world, ids)
    }

    /// The conversation opened at its last id, every message of it read.
    private func openedAll(_ world: MailWorld, _ ids: [String]) async -> ThreadModel {
        let model = ThreadModel(app: world.app, message: ids.last ?? "")
        await model.open()
        await model.settled()
        for id in ids where model.items.first(where: { $0.id == id })?.content == nil {
            await model.toggle(id)
            await model.settled()
        }
        return model
    }

    @Test func onlyTheMarkedMessageIsPhishing() async throws {
        let (world, ids) = try await middleMarked()
        let model = await openedAll(world, ids)
        let marks = ids.map { id in model.items.first { $0.id == id }?.content?.phishing }
        #expect(marks == [false, true, false])
    }

    @Test func notPhishingReportsOnlyThatMessage() async throws {
        let (world, ids) = try await middleMarked()
        let model = await openedAll(world, ids)
        model.notPhishing(ids[1])
        #expect(model.items.first { $0.id == ids[1] }?.content?.phishing == false, "cleared at once")
        await model.settled()
        #expect(await world.commands("mail.report").isEmpty, "nothing reaches the engine in the window")
        await world.app.pendingMail.commit()
        let sent = try #require(await world.commands("mail.report").last)
        #expect(sent.params["ids"] == ids[1])
        #expect(sent.params["notJunk"] == "yes")
        #expect(!model.isGone, "the conversation stays open")
    }

    @Test func notPhishingUndoneSendsNothing() async throws {
        let (world, ids) = try await middleMarked()
        let model = await openedAll(world, ids)
        model.notPhishing(ids[1])
        await model.settled()
        world.app.pendingMail.undo()
        #expect(model.items.first { $0.id == ids[1] }?.content?.phishing == true, "the warning is back")
        await world.app.pendingMail.commit()
        #expect(await world.commands("mail.report").isEmpty)
    }

    /// Opened from the Inbox, a marked message of the conversation that is in Archive stays there
    /// and in view; opened from Junk, a marked message in Junk leaves the view for the Inbox.
    @Test func notPhishingMovesOnlyOutOfJunk() async throws {
        var inbox = "", archived = "", junked = "", inboxCopy = "", inJunk = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            inbox = await mail.add(account, subject: "Hej", thread: "t")
            archived = await mail.add(account, .archive, subject: "Hej", thread: "t")
            await mail.setBody(archived, FakeMailEngine.Body(text: "archived", phishing: true))
            junked = await mail.add(account, .junk, subject: "Lås", thread: "j")
            await mail.setBody(junked, FakeMailEngine.Body(text: "junked", phishing: true))
            inboxCopy = await mail.add(account, subject: "Lås", thread: "j")
            await mail.setBody(inboxCopy, FakeMailEngine.Body(text: "in the Inbox", phishing: true))
            inJunk = account
        }
        let fromInbox = await openedAll(world, [archived, inbox])
        fromInbox.notPhishing(archived)
        await fromInbox.settled()
        #expect(fromInbox.items.contains { $0.id == archived }, "the archived message stays in view")
        await world.app.pendingMail.commit()
        #expect(await world.mail.message(archived)?.folder == world.mail.folder(inJunk, .archive))

        let fromJunk = await openedAll(world, [inboxCopy, junked])
        fromJunk.notPhishing(inboxCopy)
        await fromJunk.settled()
        #expect(!world.app.pendingMail.hidden.contains(inboxCopy), "the Inbox copy stays in view")
        await world.app.pendingMail.commit()
        fromJunk.notPhishing(junked)
        await fromJunk.settled()
        #expect(world.app.pendingMail.hidden.contains(junked), "out of Junk, it leaves the view")
        await world.app.pendingMail.commit()
        #expect(await world.mail.message(junked)?.folder == world.mail.folder(inJunk, .inbox))
    }

    /// The engine does not take Not phishing: the warning comes back.
    @Test func aFailedNotPhishingBringsTheWarningBack() async throws {
        let (world, ids) = try await middleMarked()
        await world.mail.failChange(of: ids[1], code: "server_failed")
        let model = await openedAll(world, ids)
        model.notPhishing(ids[1])
        await world.app.pendingMail.commit()
        await model.settled()
        #expect(world.app.pendingMail.failed)
        #expect(model.items.first { $0.id == ids[1] }?.content?.phishing == true, "the warning is back")
    }

    @Test func aLinkInTheMarkedMessageWarns() async throws {
        let (world, ids) = try await middleMarked()
        let model = await openedAll(world, ids)
        let url = try #require(URL(string: "https://example.org/login"))
        #expect(model.linkTarget(url, in: ids[1]).phishing)
        #expect(!model.linkTarget(url, in: ids[0]).phishing)
    }
}
