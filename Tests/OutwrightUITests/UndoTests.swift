// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// A move or delete waits out the undo window before it reaches the engine; meanwhile its rows are hidden.
@MainActor @Suite struct UndoTests {
    private func ids(_ model: InboxModel) -> Set<String> {
        Set(model.sections.flatMap(\.rows).map(\.id))
    }

    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "undo-\(UUID().uuidString)"))
    }

    /// One account and one message in its Inbox.
    private func one() async throws -> (MailWorld, String, String) {
        var account = ""
        var id = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            id = await mail.add(account)
        }
        return (world, account, id)
    }

    @Test func stagedDeleteHidesRowsAndUndoBringsThemBack() async throws {
        let (world, account, id) = try await one()
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: try defaults())
        await model.settled()
        model.swipe(.trailing, on: id)
        await model.settled()
        #expect(ids(model).isEmpty)
        #expect(model.pending.current != nil)
        model.pending.undo()
        await model.settled()
        #expect(ids(model) == [id])
        #expect(model.pending.current == nil)
        #expect(await world.commands("mail.delete").isEmpty)
        #expect(await world.mail.message(id)?.folder == world.mail.folder(account, .inbox))
    }

    /// Select all and Delete over many conversations of one message each: the toast comes at once,
    /// without asking the engine for each conversation's messages, and the delete is one call.
    @Test func testBulkDeleteOneEngineCall() async throws {
        var account = ""
        var threaded: [String] = []
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            for _ in 0..<40 { _ = await mail.add(account) }
            // One conversation of two messages: both go.
            threaded = [await mail.add(account, thread: "t-pair"), await mail.add(account, thread: "t-pair")]
        }
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: try defaults())
        let pending = model.pending
        await model.settled()
        let shown = ids(model)
        #expect(shown.count == 41)
        let threadsBefore = await world.commands("mail.thread").count
        model.selectAll()
        model.deleteSelected()
        await model.settled()
        #expect(pending.current != nil)
        let threadReads = await world.commands("mail.thread").count - threadsBefore
        #expect(threadReads <= 1)
        await pending.commit()
        let deletes = await world.commands("mail.delete")
        #expect(deletes.count == 1)
        let deleted = Set(deletes.flatMap { ($0.params["ids"] ?? "").split(separator: ",").map(String.init) })
        #expect(deleted.isSuperset(of: threaded))
        #expect(deleted.count == 42)
        _ = account
    }

    @Test func stagedActionsReachTheEngineAfterTheWindow() async throws {
        let (world, account, id) = try await one()
        let pending = PendingMail(sleep: { _ in })
        pending.commitChanges = { [app = world.app] in await app.commitMail($0) }
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: try defaults(), pending: pending)
        await model.settled()
        model.swipe(.trailing, on: id)
        await model.settled()
        await pending.timer?.value
        await pending.commit()
        #expect(pending.current == nil)
        #expect(await world.mail.message(id)?.folder == world.mail.folder(account, .trash))
        #expect(await world.commands("mail.delete").map { $0.params["ids"] } == [id])
        await model.settled()
        #expect(ids(model).isEmpty)
    }

    @Test func stagingASecondBatchCommitsTheFirst() async throws {
        var account = ""
        var first = ""
        var second = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            first = await mail.add(account)
            second = await mail.add(account)
        }
        let pending = world.app.pendingMail
        pending.stage([.delete([first])], hiding: [first], text: "Deleted")
        pending.stage([.archive([second])], hiding: [second], text: "Archived")
        try await world.until { await world.mail.message(first)?.folder == world.mail.folder(account, .trash) }
        #expect(await world.mail.message(first)?.folder == world.mail.folder(account, .trash))
        #expect(await world.mail.message(second)?.folder == world.mail.folder(account, .inbox))
        #expect(pending.current?.hidden == [second])
    }

    @Test func flagIsMadeAtOnceWhileAnArchiveWaits() async throws {
        var account = ""
        var archived = ""
        var flagged = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            archived = await mail.add(account)
            flagged = await mail.add(account)
        }
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: try defaults())
        await model.settled()
        model.archive([archived])
        await model.settled()
        model.beginSelecting(flagged)
        model.flagSelected()
        await model.settled()
        #expect(await world.mail.message(flagged)?.flagged == true)
        #expect(await world.mail.message(archived)?.folder == world.mail.folder(account, .inbox))
        #expect(model.pending.current?.hidden == [archived])
        await model.pending.commit()
        #expect(await world.mail.message(archived)?.folder == world.mail.folder(account, .archive))
        #expect(await world.mail.message(flagged)?.flagged == true)
    }

    @Test func aMessageGoneDuringTheWindowIsNoFailure() async throws {
        var account = ""
        var gone = ""
        var kept = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            gone = await mail.add(account, .trash)
            kept = await mail.add(account)
        }
        let pending = world.app.pendingMail
        pending.stage([.delete([gone, kept])], hiding: [gone, kept], text: "Deleted")
        // Gone from the Trash for good meanwhile: the engine answers it not found.
        _ = await world.mail.answer(CommandRequest(command: "mail.delete", params: ["ids": gone]))
        await pending.commit()
        #expect(!pending.failed)
        #expect(await world.mail.message(kept)?.folder == world.mail.folder(account, .trash))
    }

    /// A message the engine could not archive (its account has no Archive) comes back into the list
    /// and the failure shows; the others archived stay out.
    @Test func aMessageTheEngineCouldNotChangeComesBackAndTheFailureShows() async throws {
        var account = ""
        var archived = ""
        var refused = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            archived = await mail.add(account)
            refused = await mail.add(account)
        }
        await world.mail.failChange(of: refused, code: "no_archive")
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: try defaults())
        await model.settled()
        model.archive([archived, refused])
        await model.settled()
        #expect(ids(model).isEmpty)
        await model.pending.commit()
        try await waitUntil { ids(model) == [refused] }
        await model.settled()
        #expect(model.pending.failed)
        #expect(ids(model) == [refused])
        #expect(await world.mail.message(archived)?.folder == world.mail.folder(account, .archive))
    }

    /// The rows chosen leave the list the moment they are deleted, before their conversations are
    /// read from the engine; their batch then takes every message of them.
    @Test func chosenRowsLeaveAtOnce() async throws {
        // A conversation of two: its messages are read from the engine (`mail.thread`) before the
        // batch is staged, and the row has left meanwhile.
        var earlier = ""
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            earlier = await mail.add(account, thread: "t-two", date: Date(timeIntervalSince1970: 1_800_000_000))
            id = await mail.add(account, thread: "t-two", date: Date(timeIntervalSince1970: 1_800_000_060))
        }
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: try defaults())
        await model.settled()
        #expect(ids(model) == [id])
        await world.mail.hold("mail.thread")
        model.delete([id])
        #expect(ids(model).isEmpty)
        // Still gone while the conversation is being read.
        try await world.mail.whenHeld("mail.thread")
        #expect(ids(model).isEmpty)
        await world.mail.release("mail.thread")
        await model.settled()
        #expect(ids(model).isEmpty)
        #expect(model.pending.current?.hidden == [id, earlier])
        model.pending.undo()
        await model.settled()
        #expect(ids(model) == [id])
    }

    /// A batch whose commit the engine refused stays a failure when the next batch is staged after it.
    @Test func aFailedCommitSurvivesTheNextStage() async throws {
        var first = ""
        var second = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            first = await mail.add(account)
            second = await mail.add(account)
        }
        await world.mail.fail("mail.move")
        let pending = world.app.pendingMail
        pending.stage([.move([first], folder: "f999")], hiding: [first], text: "Moved")
        pending.stage([.delete([second])], hiding: [second], text: "Deleted")
        // The first batch's commit, not the second's.
        await pending.settle(before: [String]())
        #expect(pending.failed)
        pending.undo()
        #expect(!pending.failed)
    }

    /// Mark all read commits a staged batch first; a refusal there is kept as one.
    @Test func aFailedCommitBeforeAChangeAtOnceIsKept() async throws {
        let (world, _, id) = try await one()
        await world.mail.fail("mail.move")
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: try defaults())
        await model.settled()
        model.pending.stage([.move([id], folder: "f999")], hiding: [id], text: "Moved")
        model.markAllRead()
        await model.settled()
        #expect(model.pending.current == nil)
        #expect(model.pending.failed)
    }

    @Test func theDrawerLeavesOutStagedUnreadMessages() async throws {
        var account = ""
        var unread = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            unread = await mail.add(account)
            await mail.add(account)
        }
        let inbox = await world.mail.folder(account, .inbox)
        let pending = world.app.pendingMail
        let drawer = DrawerModel(app: world.app, selected: account, pending: pending)
        func inboxUnread() -> Int? {
            drawer.sections.last?.folders.first { $0.id == inbox }?.unread
        }
        #expect(inboxUnread() == 2)
        pending.stage([.archive([unread])], hiding: [unread], text: "Archived", unread: [inbox: 1])
        #expect(inboxUnread() == 1)
        pending.undo()
        #expect(inboxUnread() == 2)
    }

    @Test func goingToTheBackgroundCommitsBeforeTheEngineIsSuspended() async throws {
        let (world, account, id) = try await one()
        let app = world.app
        app.pendingMail.stage([.archive([id])], hiding: [id], text: "Archived")
        await app.sceneChanged(toActive: false).value
        #expect(app.pendingMail.current == nil)
        #expect(await world.mail.message(id)?.folder == world.mail.folder(account, .archive))
    }

    @Test func theReadingViewLeavesOutHiddenMessages() async throws {
        let (world, _, id) = try await one()
        let thread = ThreadModel(app: world.app, message: id)
        await thread.open()
        #expect(thread.items.map(\.id) == [id])
        world.app.pendingMail.stage([.delete([id])], hiding: [id], text: "Deleted")
        await thread.settled()
        #expect(thread.items.isEmpty)
        #expect(thread.isGone)
    }
}
