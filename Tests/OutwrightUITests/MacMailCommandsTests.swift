// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// What the Mac's mail commands do to the rows chosen: replies open in windows, the changes go to
/// the engine through the list, Move opens the picker, a delete in Trash asks, and opening a row is
/// a window of its own or, in Drafts, compose.
@MainActor @Suite struct MacMailCommandsTests {
    private struct Setup {
        let world: MailWorld
        let inbox: InboxModel
        let selection: MacMailSelection
        let commands: MacMailCommands
        let messages: [String]
    }

    private func setup(_ kind: MailFolderKind = .inbox) async throws -> Setup {
        var messages: [String] = []
        var folder = ""
        let world = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
            let anna = await mail.addAccount("anna@example.org")
            messages = [await mail.add(anna, kind, unread: false), await mail.add(anna, kind)]
            folder = await mail.folder(anna, kind)
        }
        let defaults = try #require(UserDefaults(suiteName: "mac-commands-\(UUID().uuidString)"))
        let inbox = InboxModel(app: world.app, scope: .folder(folder), defaults: defaults)
        await inbox.settled()
        let selection = MacMailSelection()
        selection.rowsChanged(inbox.sections.flatMap(\.rows))
        return Setup(
            world: world, inbox: inbox, selection: selection,
            commands: MacMailCommands(app: world.app, inbox: inbox, selection: selection), messages: messages)
    }

    @Test func answersOpenComposeWindowsForTheOneRowChosen() async throws {
        let setup = try await setup()
        let one: Set = [setup.messages[0]]
        setup.commands.perform(.reply, on: one)
        setup.commands.perform(.forward, on: one)
        #expect(setup.world.app.composeWindows.map(\.kind) == [.reply(setup.messages[0]), .forward(setup.messages[0])])
        // Two rows have no one message to answer.
        setup.commands.perform(.replyAll, on: Set(setup.messages))
        #expect(setup.world.app.composeWindows.count == 2)
    }

    @Test func readFlagAndArchiveGoToTheEngine() async throws {
        let setup = try await setup()
        let (read, unread) = (setup.messages[0], setup.messages[1])
        setup.commands.perform(.markRead, on: [unread])
        setup.commands.perform(.markUnread, on: [read])
        setup.commands.perform(.flag, on: [read])
        await setup.inbox.settled()
        #expect(await setup.world.mail.message(unread)?.unread == false)
        #expect(await setup.world.mail.message(read)?.unread == true)
        #expect(await setup.world.mail.message(read)?.flagged == true)

        setup.commands.perform(.archive, on: [read])
        await setup.inbox.settled()
        #expect(!setup.inbox.shows(read))
    }

    @Test func moveOpensThePickerForTheRows() async throws {
        let setup = try await setup()
        setup.commands.perform(.move, on: [setup.messages[1]])
        #expect(setup.commands.moving?.ids == [setup.messages[1]])
    }

    /// Outside Junk, Report junk's Junk and Phishing are offered and go to the engine as reports; in
    /// Junk only Not junk is, sending them to the Inbox.
    @Test func reportJunkPhishingAndNotJunk() async throws {
        let setup = try await setup()
        let (one, other) = (setup.messages[0], setup.messages[1])
        let actions = setup.commands.actions([one])
        #expect(actions.canReport && !actions.canNotJunk)
        setup.commands.perform(.reportPhishing, on: [one])
        setup.commands.perform(.reportJunk, on: [other])
        await setup.inbox.settled()
        await setup.inbox.pending.commit()
        let reports = await setup.world.commands("mail.report").map(\.params)
        #expect(reports.contains(["ids": one, "phishing": "yes"]))
        #expect(reports.contains(["ids": other]))

        let junk = try await self.setup(.junk)
        let inJunk = junk.commands.actions([junk.messages[0]])
        #expect(!inJunk.canReport && inJunk.canNotJunk)
        junk.selection.rows = [junk.messages[0]]
        #expect(junk.commands.target.allows(.notJunk) && !junk.commands.target.allows(.reportJunk))
        junk.commands.perform(.notJunk, on: [junk.messages[0]])
        await junk.inbox.settled()
        await junk.inbox.pending.commit()
        #expect(await junk.world.commands("mail.report").last?.params == ["ids": junk.messages[0], "notJunk": "yes"])
    }

    /// The Message menu's Block Sender on the row in front stages it and sends `mail.block` after the
    /// undo window.
    @Test func macMessageMenuBlocksSender() async throws {
        let setup = try await setup()
        let one = setup.messages[0]
        setup.selection.rows = [one]
        #expect(setup.commands.target.allows(.blockSender))
        setup.commands.target(.blockSender)
        await setup.inbox.settled()
        #expect(!setup.inbox.shows(one))
        #expect(await setup.world.commands("mail.block").isEmpty)
        await setup.inbox.pending.commit()
        #expect(await setup.world.commands("mail.block").last?.params == ["ids": one])

        let junk = try await self.setup(.junk)
        junk.selection.rows = [junk.messages[0]]
        #expect(!junk.commands.target.allows(.blockSender))
    }

    @Test func aDeleteInTrashAsksFirstAndNothingChosenDoesNothing() async throws {
        let setup = try await setup(.trash)
        setup.commands.perform(.delete, on: [])
        #expect(setup.commands.deletingForGood == nil)
        setup.commands.perform(.delete, on: [setup.messages[0]])
        #expect(setup.commands.deletingForGood?.ids == [setup.messages[0]])
        await setup.inbox.settled()
        #expect(setup.inbox.shows(setup.messages[0]))
    }

    @Test func openingAMessageIsAWindowOfItsOwn() async throws {
        let setup = try await setup()
        setup.commands.open(Set(setup.messages))
        #expect(setup.world.app.messageWindows.isEmpty)
        setup.commands.open([setup.messages[0]])
        #expect(setup.world.app.messageWindows.map(\.message) == [setup.messages[0]])
        #expect(setup.world.app.composeWindows.isEmpty)
    }

    @Test func openingADraftWritesOnIt() async throws {
        let setup = try await setup(.drafts)
        setup.commands.open([setup.messages[0]])
        #expect(setup.world.app.composeWindows.map(\.kind) == [.draft(setup.messages[0])])
        #expect(setup.world.app.messageWindows.isEmpty)
    }

    /// The menu bar's commands act on the rows chosen in the list.
    @Test func theTargetActsOnTheChosenRows() async throws {
        let setup = try await setup()
        let target = setup.commands.target
        #expect(!target.allows(.reply))
        setup.selection.rows = [setup.messages[0]]
        let chosen = setup.commands.target
        #expect(chosen.allows(.reply))
        chosen(.reply)
        #expect(setup.world.app.composeWindows.map(\.kind) == [.reply(setup.messages[0])])
        #expect(setup.commands.actions([setup.messages[0]]).replyTarget == setup.messages[0])
    }

    /// The menu bar's commands as the list gives them to it are the same through a redraw (so the
    /// main menu is not made again), and change when the rows chosen or what they allow change.
    @Test func theTargetChangesOnlyWithTheChosenRowsOrWhatTheyAllow() async throws {
        let setup = try await setup()
        let (read, unread) = (setup.messages[0], setup.messages[1])
        setup.selection.rows = [unread]
        let before = setup.commands.target
        #expect(setup.commands.target == before)
        setup.selection.rows = [read]
        #expect(setup.commands.target != before)
        setup.selection.rows = [unread]
        #expect(setup.commands.target == before)
        setup.commands.perform(.markRead, on: [unread])
        await setup.inbox.settled()
        setup.selection.rowsChanged(setup.inbox.sections.flatMap(\.rows))
        #expect(setup.commands.target.actions != before.actions)
        #expect(setup.commands.target != before)
    }

    /// Two targets are the same when they act on the same thing with the same commands enabled,
    /// whatever closure a redraw made; not when they act on another conversation.
    @Test func aTargetIsItsSubjectAndItsActions() {
        let actions = MailActions(selection: MailSelection(rows: []))
        let one = MailCommandTarget(actions: actions, subject: "t1") { _ in }
        #expect(MailCommandTarget(actions: actions, subject: "t1") { _ in } == one)
        #expect(MailCommandTarget(actions: actions, subject: "t2") { _ in } != one)
    }

    /// A conversation's target is its own model's, held while it is compared: another model with
    /// the same commands enabled is another target, though the first is gone and its memory reused.
    @Test func aConversationsTargetIsItsOwnModels() async throws {
        let world = try await MailWorld.make()
        let actions = MailActions(selection: MailSelection(rows: []))
        var first: ThreadModel? = ThreadModel(app: world.app, message: "m1")
        let kept = first.map { MailCommandTarget(actions: actions, owner: $0) { _ in } }
        let same = first.map { MailCommandTarget(actions: actions, owner: $0) { _ in } }
        #expect(kept == same)
        weak let gone = first
        first = nil
        #expect(gone != nil, "the target holds its model while it is kept")
        for index in 0..<64 {
            let other = ThreadModel(app: world.app, message: "m\(index)")
            #expect(MailCommandTarget(actions: actions, owner: other) { _ in } != kept)
        }
    }
}
#endif
