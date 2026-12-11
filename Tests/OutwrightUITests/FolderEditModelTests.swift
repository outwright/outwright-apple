// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// Making, renaming, moving and deleting folders from the drawer, on the engine.
@MainActor @Suite struct FolderEditModelTests {
    /// The app on a fake engine with one account, anna, and what `build` adds.
    private func world(
        _ build: (FakeMailEngine, String) async -> Void = { _, _ in }
    ) async throws -> (MailWorld, String) {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            await build(mail, anna)
        }
        return (world, anna)
    }

    private func folder(_ world: MailWorld, _ name: String) throws -> MailFolder {
        try #require(world.app.engineFolders.first { $0.name == name })
    }

    private func kind(_ world: MailWorld, _ kind: MailFolderKind) throws -> MailFolder {
        try #require(world.app.engineFolders.first { $0.kind == kind })
    }

    @Test func testCreateFolder() async throws {
        let (world, anna) = try await world { mail, anna in await mail.addFolder(anna, "Projects") }
        let projects = try folder(world, "Projects")
        guard case let .done(made) = await world.app.folderEdits.create(named: " Kvitton & Öre ", in: projects, account: anna)
        else {
            Issue.record("not made")
            return
        }
        let sent = await world.commands("mail.folder_create").map(\.params)
        #expect(sent == [["account": anna, "name": "Kvitton & Öre", "parent": projects.id]])
        // It shows at once.
        #expect(world.app.engineFolders.first { $0.id == made }?.name == "Kvitton & Öre")
        guard case .done = await world.app.folderEdits.create(named: "Top", in: nil, account: anna) else {
            Issue.record("not made at the top")
            return
        }
        #expect(await world.commands("mail.folder_create").last?.params == ["account": anna, "name": "Top"])
    }

    @Test func anEngineRefusalIsShownAsAProblem() async throws {
        let (world, anna) = try await world { mail, _ in await mail.fail("mail.folder_create", code: "invalid_name") }
        let before = world.app.engineFolders
        guard case .problem = await world.app.folderEdits.create(named: "a/b", in: nil, account: anna) else {
            Issue.record("the refusal wasn't shown")
            return
        }
        #expect(world.app.engineFolders == before)
    }

    @Test func renameAndMoveGoToTheEngine() async throws {
        let (world, _) = try await world { mail, anna in
            await mail.addFolder(anna, "Projects")
            await mail.addFolder(anna, "Clubs")
        }
        let edits = world.app.folderEdits
        let clubs = try folder(world, "Clubs")
        let projects = try folder(world, "Projects")
        #expect(await edits.rename(clubs, to: " Teams ") == nil)
        #expect(await world.commands("mail.folder_rename").map(\.params) == [["id": clubs.id, "name": "Teams"]])
        #expect(world.app.engineFolders.first { $0.id == clubs.id }?.name == "Teams")
        #expect(await edits.move(clubs, under: projects) == nil)
        #expect(await edits.move(clubs, under: nil) == nil)
        let moves = await world.commands("mail.folder_move").map(\.params)
        #expect(moves == [["id": clubs.id, "parent": projects.id], ["id": clubs.id]])
    }

    @Test func specialFoldersOfferOnlyNewSubfolder() async throws {
        let (world, _) = try await world { mail, anna in await mail.addFolder(anna, "Receipts") }
        let edits = world.app.folderEdits
        #expect(edits.actions(for: try kind(world, .sent)) == [.newSubfolder])
        #expect(edits.actions(for: try kind(world, .archive)) == [.newSubfolder])
        #expect(edits.actions(for: try folder(world, "Receipts")) == [.newSubfolder, .rename, .move, .delete])
    }

    @Test func theInboxTakesNoSubfoldersAndIsNoPlaceToMoveTo() async throws {
        let (world, _) = try await world { mail, anna in await mail.addFolder(anna, "Projects") }
        let edits = world.app.folderEdits
        #expect(edits.actions(for: try kind(world, .inbox)).isEmpty)
        #expect(!edits.moveDestinations(for: try folder(world, "Projects")).map(\.folder.kind).contains(.inbox))
    }

    @Test func moveDestinationsLeaveOutTheFolderAndItsSubtree() async throws {
        let (world, _) = try await world { mail, anna in
            let projects = await mail.addFolder(anna, "Projects")
            await mail.addFolder(anna, "2026", parent: projects)
            await mail.addFolder(anna, "Clubs")
        }
        let names = world.app.folderEdits.moveDestinations(for: try folder(world, "Projects")).map(\.folder.name)
        #expect(!names.contains("Projects"))
        #expect(!names.contains("2026"))
        #expect(names.contains("Clubs"))
        #expect(names.contains("Archive"))
    }

    @Test func aFolderHoldingASpecialFolderOffersOnlyNewSubfolder() async throws {
        let (world, _) = try await world { mail, anna in
            let stuff = await mail.addFolder(anna, "Stuff")
            await mail.addFolder(anna, "Spam", kind: .junk, parent: stuff)
        }
        #expect(world.app.folderEdits.actions(for: try folder(world, "Stuff")) == [.newSubfolder])
    }

    /// The folders holding a special folder, worked out once for every folder, are the ones the
    /// folder-by-folder check finds: deep chains, several accounts, a parent that is not there and
    /// a loop of parents among them.
    @Test func foldersHoldingASpecialFolderAgreeWithTheTree() {
        func folder(_ id: String, _ account: String, _ kind: MailFolderKind = .other, parent: String? = nil) -> MailFolder {
            MailFolder(id: id, account: account, name: id, parent: parent, kind: kind)
        }
        let folders = [
            folder("a-top", "a"), folder("a-mid", "a", parent: "a-top"), folder("a-low", "a", parent: "a-mid"),
            folder("a-spam", "a", .junk, parent: "a-low"), folder("a-plain", "a"),
            folder("a-orphan", "a", .sent, parent: "gone"),
            folder("a-loop1", "a", parent: "a-loop2"), folder("a-loop2", "a", .archive, parent: "a-loop1"),
            folder("b-top", "b"), folder("b-sent", "b", .sent, parent: "b-top"),
            folder("b-cross", "b", .trash, parent: "a-plain")
        ]
        let held = FolderEdits.holdingSpecial(folders)
        for top in folders {
            let among = folders.filter { $0.account == top.account }
            let expected = among.contains { $0.kind != .other && FolderEdits.isUnder($0, top, among: among) }
            #expect((held[top.account]?.contains(top.id) ?? false) == expected, "\(top.id)")
        }
        #expect(held["a"]?.contains("a-top") == true)
        #expect(held["b"]?.contains("b-top") == true)
        #expect(held["a"]?.contains("a-plain") != true)
    }

    /// What a folder offers follows the folders as they change: a special folder moved under it
    /// leaves it only New subfolder, and moved away again gives the rest back.
    @Test func aFoldersActionsFollowASpecialFolderMovedUnderIt() async throws {
        let (world, _) = try await world { mail, anna in
            await mail.addFolder(anna, "Stuff")
            await mail.addFolder(anna, "Spam", kind: .junk)
        }
        let edits = world.app.folderEdits
        let stuff = try folder(world, "Stuff")
        let spam = try folder(world, "Spam")
        #expect(edits.actions(for: stuff) == [.newSubfolder, .rename, .move, .delete])
        #expect(await edits.move(spam, under: stuff) == nil)
        #expect(edits.actions(for: stuff) == [.newSubfolder])
        #expect(await edits.move(spam, under: nil) == nil)
        #expect(edits.actions(for: stuff) == [.newSubfolder, .rename, .move, .delete])
    }

    /// Deleting asks first with the engine's question, the server's count in it; the yes deletes.
    @Test func testDeleteFolderShowsTodaysChoice() async throws {
        let (world, _) = try await world { mail, anna in
            let old = await mail.addFolder(anna, "Old")
            await mail.setServerCount(old, 3)
        }
        let old = try folder(world, "Old")
        #expect(await world.app.folderEdits.askDelete(old) == .ask(.count(3)))
        #expect(await world.mail.chosenDeletes.isEmpty, "asking deletes nothing")
        #expect(world.app.engineFolders.contains { $0.id == old.id })
        #expect(await world.app.deleteFolder(old) == nil)
        #expect(await world.mail.chosenDeletes == [old.id])
        #expect(!world.app.engineFolders.contains { $0.id == old.id })
    }

    @Test func aDeleteTheServerCannotCountWarnsOfEverything() async throws {
        let (world, _) = try await world { mail, anna in await mail.addFolder(anna, "Old") }
        #expect(await world.app.folderEdits.askDelete(try folder(world, "Old")) == .ask(.unknown))
    }

    @Test func aFolderDeleteCommitsAStagedMoveFirst() async throws {
        var message = ""
        let (world, _) = try await world { mail, anna in
            await mail.addFolder(anna, "Old")
            message = await mail.add(anna, .inbox)
        }
        let old = try folder(world, "Old")
        let move = MailChange.move([message], folder: old.id)
        world.app.pendingMail.stage([move], hiding: [message], text: "Moved")
        #expect(await world.app.deleteFolder(old) == nil)
        #expect(world.app.pendingMail.current == nil, "the staged move goes before the folder")
        let order = await world.engine.commands.map(\.command).filter { $0 == "mail.move" || $0 == "mail.folder_delete" }
        #expect(order.first == "mail.move")
        #expect(order.last == "mail.folder_delete")
    }

    @Test func deletingTheFolderInViewOpensAllInboxes() async throws {
        let (world, _) = try await world { mail, anna in await mail.addFolder(anna, "Old") }
        let old = try folder(world, "Old")
        world.app.open(old.id)
        await world.app.deleteFolder(old)
        #expect(world.app.scope == .allAccounts)
    }

    /// One folder change of an account at a time: while one waits for the server none other is
    /// offered (the move picker's New folder neither), one made anyway says why, and the
    /// broadcast when the server took it frees the account.
    @Test func testChangeWaitingBlocksSecondChange() async throws {
        let (world, anna) = try await world { mail, anna in
            await mail.addFolder(anna, "Clubs")
            await mail.setFolderChangesWait(true)
        }
        let edits = world.app.folderEdits
        let clubs = try folder(world, "Clubs")
        #expect(edits.actions(for: clubs) == [.newSubfolder, .rename, .move, .delete])
        #expect(world.app.newFolder(account: anna) != nil)
        guard case .done = await edits.create(named: "Receipts", in: nil, account: anna) else {
            Issue.record("not made")
            return
        }
        #expect(world.app.isFolderChangeWaiting(anna))
        #expect(edits.actions(for: clubs).isEmpty)
        #expect(world.app.newFolder(account: anna) == nil)
        #expect(await edits.rename(clubs, to: "Teams") != nil)
        await world.mail.takeFolderChanges()
        await world.broadcastFolders(anna)
        try await waitUntil { !world.app.isFolderChangeWaiting(anna) }
        #expect(edits.actions(for: clubs) == [.newSubfolder, .rename, .move, .delete])
        #expect(world.app.newFolder(account: anna) != nil)
    }

    /// A refused change the engine reports is a banner on its account, which the owner dismisses.
    @Test func testRefusalShownAndDismissed() async throws {
        let (world, anna) = try await world()
        let app = world.app
        func banner() -> AttentionItem? { app.attention(for: anna).first { $0.id == "folders.refused" } }
        await app.updateAttention()
        #expect(banner() == nil)
        await world.mail.addRefusal("r7", account: anna, name: "Receipts")
        await world.broadcastFolders(anna)
        try await waitUntil { banner() != nil }
        let item = try #require(banner())
        app.act(on: item)
        try await waitUntil { banner() == nil }
        #expect(banner() == nil)
        #expect(await world.commands("mail.folder_refusal_dismiss").map(\.params) == [["id": "r7"]])
    }
}
