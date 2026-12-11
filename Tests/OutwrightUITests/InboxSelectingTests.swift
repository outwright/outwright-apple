// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// Selection mode in the list: choosing rows, all of them, Read on the selection, and where the
/// chosen rows can be moved.
@MainActor @Suite struct InboxSelectingTests {
    private func model(_ world: MailWorld) async throws -> InboxModel {
        let defaults = try #require(UserDefaults(suiteName: "selecting-\(UUID().uuidString)"))
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: defaults)
        await model.settled()
        return model
    }

    @Test func tappingARowTogglesItAndAllIsEveryRow() async throws {
        var ids: [String] = []
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            ids = [await mail.add(anna), await mail.add(anna)]
        }
        let model = try await model(world)
        #expect(!model.allSelected)
        model.toggleSelection(ids[0])
        #expect(model.isSelecting && !model.allSelected)
        model.toggleSelection(ids[1])
        #expect(model.allSelected)
        model.toggleSelection(ids[0])
        #expect(model.selection == [ids[1]])
        model.endSelecting()
        #expect(!model.isSelecting)
    }

    @Test func anEmptyListIsNeverAllSelected() async throws {
        let world = try await MailWorld.make { mail in _ = await mail.addAccount("anna@example.org") }
        let model = try await model(world)
        model.selectAll()
        #expect(!model.allSelected)
    }

    /// Read marks the selection read, or unread when every row is read already, and ends selecting.
    @Test func readMarksReadUnlessAllAreRead() async throws {
        var ids: [String] = []
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            ids = [await mail.add(anna, unread: false), await mail.add(anna)]
        }
        let model = try await model(world)
        model.selectAll()
        #expect(!model.selectionIsRead)
        model.readSelected()
        await model.settled()
        #expect(!model.isSelecting)
        #expect(await world.mail.message(ids[1])?.unread == false)

        model.selectAll()
        #expect(model.selectionIsRead)
        model.readSelected()
        await model.settled()
        #expect(await world.mail.message(ids[0])?.unread == true)
        #expect(await world.mail.message(ids[1])?.unread == true)
    }

    @Test func readWithNothingChosenDoesNothing() async throws {
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            await mail.add(anna)
        }
        let model = try await model(world)
        model.readSelected()
        await model.settled()
        #expect(await world.commands("mail.change").isEmpty)
    }

    /// Rows of one account move to its folders, not the one they are all in; rows of two accounts
    /// have nowhere to go together.
    @Test func moveTargetsAreTheOneAccountsOtherFolders() async throws {
        var (annaMail, boMail) = ("", "")
        var receipts = ""
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            let bo = await mail.addAccount("bo@example.org")
            receipts = await mail.addFolder(anna, "Receipts")
            annaMail = await mail.add(anna)
            boMail = await mail.add(bo)
        }
        let model = try await model(world)
        let targets = model.moveTargets([annaMail]).map(\.folder.id)
        #expect(targets.contains(receipts))
        let inbox = await world.mail.folder(world.app.engineAccounts.first { $0.address == "anna@example.org" }?.id ?? "", .inbox)
        #expect(!targets.contains(inbox))
        #expect(model.moveTargets([annaMail, boMail]).isEmpty)
        #expect(model.moveTargets([]).isEmpty)
    }
}
