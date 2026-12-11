// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The mail commands given on an open conversation: what goes to the engine, what opens, and what
/// is left to the reading screen.
@MainActor @Suite struct ConversationCommandsTests {
    private func conversation(
        in kind: MailFolderKind = .inbox
    ) async throws -> (MailWorld, ThreadModel, [String]) {
        var ids: [String] = []
        let world = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
            let anna = await mail.addAccount("anna@example.org")
            for _ in 0..<2 { ids.append(await mail.add(anna, kind, thread: "t")) }
        }
        let model = ThreadModel(app: world.app, message: ids[1])
        await model.open()
        await model.settled()
        return (world, model, ids)
    }

    @Test func answersOpenComposeOnTheNewestMessage() async throws {
        let (world, model, ids) = try await conversation()
        #expect(model.perform(.reply) == .done)
        #expect(model.perform(.forward) == .done)
        #expect(world.app.composeWindows.map(\.kind) == [.reply(ids[1]), .forward(ids[1])])
    }

    @Test func flagAndReadAreMadeAtOnce() async throws {
        let (world, model, ids) = try await conversation()
        #expect(model.perform(.flag) == .done)
        #expect(model.perform(.markRead) == .done)
        await model.settled()
        try await world.until { await world.mail.message(ids[1])?.flagged == true }
        #expect(await world.mail.message(ids[1])?.flagged == true)
        #expect(await world.mail.message(ids[1])?.unread == false)
    }

    @Test func markUnreadGoesBackToTheList() async throws {
        let (_, model, _) = try await conversation()
        #expect(model.perform(.markUnread) == .backToList)
    }

    /// Mark unread goes back to the list at once: a change the engine refuses is said there.
    @Test func markUnreadThatFailsIsSaidInTheList() async throws {
        let (world, model, _) = try await conversation()
        await world.mail.fail("mail.mark")
        #expect(model.perform(.markUnread) == .backToList)
        await model.settled()
        #expect(world.app.pendingMail.failed)
    }

    @Test func moveOpensThePicker() async throws {
        let (_, model, _) = try await conversation()
        #expect(model.perform(.move) == .picksFolder)
    }

    @Test func deleteAndArchiveWaitOutTheUndoWindow() async throws {
        let (world, model, _) = try await conversation()
        #expect(model.perform(.delete) == .done)
        #expect(world.app.pendingMail.current != nil)
        world.app.pendingMail.undo()
        #expect(model.perform(.archive) == .done)
        #expect(world.app.pendingMail.current != nil)
    }

    @Test func aDeleteInTrashAsksFirst() async throws {
        let (world, model, _) = try await conversation(in: .trash)
        #expect(model.perform(.delete) == .asksDeleteForGood)
        #expect(world.app.pendingMail.current == nil)
        #expect(await world.commands("mail.change").isEmpty)
    }

    @Test func theSelectionKnowsDrafts() async throws {
        let (_, model, _) = try await conversation(in: .drafts)
        #expect(MailActions(selection: model.selection).replyTarget == nil)
        #expect(model.perform(.reply) == .done)
    }
}
