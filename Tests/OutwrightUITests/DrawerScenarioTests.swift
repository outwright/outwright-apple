// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The drawer's folders and what the owner does to them: counts across accounts, favourites, and
/// making, renaming, moving and deleting a folder, with what the engine refuses told as a banner.
@MainActor @Suite struct DrawerScenarioTests {
    private static func folder(_ app: AppModel, _ name: String) throws -> MailFolder {
        try #require(app.engineFolders.first { $0.name == name })
    }

    private static func kind(_ app: AppModel, _ kind: MailFolderKind, of account: String) throws -> MailFolder {
        try #require(app.engineFolders.first { $0.kind == kind && $0.account == account })
    }

    @Test(.scenario) func foldersInTheDrawer() async throws {
        var made = ("", "", "", "")
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            let bo = await mail.addAccount("bo@example.org")
            await mail.add(anna)
            await mail.add(anna)
            await mail.add(bo)
            await mail.add(bo, .archive)
            await mail.add(anna, unread: false)
            let projects = await mail.addFolder(anna, "Projects")
            await mail.addFolder(anna, "2026", parent: projects)
            await mail.addFolder(anna, "Clubs")
            let old = await mail.addFolder(anna, "Old")
            await mail.setServerCount(old, 3)
            await mail.addFolder(anna, "Stuff")
            await mail.addFolder(anna, "Spam", kind: .junk)
            made = (anna, bo, projects, old)
        }
        defer { world.close() }
        let (anna, bo, _, _) = made
        let app = world.app
        let edits = app.folderEdits
        func folder(_ name: String) throws -> MailFolder { try Self.folder(app, name) }
        func kind(_ kind: MailFolderKind, of account: String) throws -> MailFolder { try Self.kind(app, kind, of: account) }

        try await step("the default account is the one kept, else the first, and All Inboxes counts each Inbox once, with or without favourites") {
            #expect(app.shownDefaultAccount(bo.uppercased()) == bo)
            #expect(app.shownDefaultAccount("") == anna && app.shownDefaultAccount("gone") == anna)
            #expect(AppModel().shownDefaultAccount(bo).isEmpty)
            let model = DrawerModel(app: app, selected: nil)
            #expect(model.inboxUnread == 3)
            await model.setFavorites([try kind(.inbox, of: anna).id])
            #expect(model.sections.first?.kind == .favorites && model.inboxUnread == 3)
            let defaults = freshDefaults()
            #expect(InboxModel(app: app, scope: .allAccounts, defaults: defaults).showsAccountColors)
            #expect(!InboxModel(app: app, scope: .folder(try kind(.inbox, of: anna).id), defaults: defaults).showsAccountColors)
        }
        try await step("a folder is made trimmed under its parent or at the top and shows at once, and a refusal is a problem") {
            let projects = try folder("Projects")
            guard case .done(let created) = await edits.create(named: " Kvitton & Öre ", in: projects, account: anna) else {
                Issue.record("not made")
                return
            }
            #expect(await world.commands("mail.folder_create").map(\.params) == [["account": anna, "name": "Kvitton & Öre", "parent": projects.id]])
            #expect(app.engineFolders.first { $0.id == created }?.name == "Kvitton & Öre")
            guard case .done = await edits.create(named: "Top", in: nil, account: anna) else {
                Issue.record("not made at the top")
                return
            }
            #expect(await world.commands("mail.folder_create").last?.params == ["account": anna, "name": "Top"])
            await world.mail.fail("mail.folder_create", code: "invalid_name")
            let before = app.engineFolders
            guard case .problem = await edits.create(named: "a/b", in: nil, account: anna) else {
                Issue.record("the refusal wasn't shown")
                return
            }
            #expect(app.engineFolders == before)
            await world.mail.succeed("mail.folder_create")
        }
        try await step("rename and move go to the engine, what a folder offers follows its kind and what it holds, and the places to move to leave out its own subtree") {
            let clubs = try folder("Clubs")
            let projects = try folder("Projects")
            #expect(await edits.rename(clubs, to: " Teams ") == nil)
            #expect(await world.commands("mail.folder_rename").map(\.params) == [["id": clubs.id, "name": "Teams"]])
            #expect(app.engineFolders.first { $0.id == clubs.id }?.name == "Teams")
            #expect(await edits.move(clubs, under: projects) == nil)
            #expect(await edits.move(clubs, under: nil) == nil)
            #expect(await world.commands("mail.folder_move").map(\.params) == [["id": clubs.id, "parent": projects.id], ["id": clubs.id]])
            #expect(edits.actions(for: try kind(.inbox, of: anna)).isEmpty)
            #expect(edits.actions(for: try kind(.sent, of: anna)) == [.newSubfolder])
            #expect(edits.actions(for: try kind(.archive, of: anna)) == [.newSubfolder])
            #expect(edits.actions(for: projects) == [.newSubfolder, .rename, .move, .delete])
            let names = edits.moveDestinations(for: projects).map(\.folder.name)
            #expect(!names.contains("Projects") && !names.contains("2026") && names.contains("Teams") && names.contains("Archive"))
            #expect(!edits.moveDestinations(for: projects).map(\.folder.kind).contains(.inbox))
            let stuff = try folder("Stuff")
            let spam = try folder("Spam")
            #expect(edits.actions(for: stuff) == [.newSubfolder, .rename, .move, .delete])
            #expect(await edits.move(spam, under: stuff) == nil)
            #expect(edits.actions(for: stuff) == [.newSubfolder], "a folder holding a special folder offers only a new subfolder")
            #expect(await edits.move(spam, under: nil) == nil)
            #expect(edits.actions(for: stuff) == [.newSubfolder, .rename, .move, .delete])
        }
        try await step("which folders hold a special folder agrees with the tree, loops and strays included") {
            func make(_ id: String, _ account: String, _ kind: MailFolderKind = .other, parent: String? = nil) -> MailFolder {
                MailFolder(id: id, account: account, name: id, parent: parent, kind: kind)
            }
            let folders = [
                make("a-top", "a"), make("a-mid", "a", parent: "a-top"), make("a-low", "a", parent: "a-mid"),
                make("a-spam", "a", .junk, parent: "a-low"), make("a-plain", "a"), make("a-orphan", "a", .sent, parent: "gone"),
                make("a-loop1", "a", parent: "a-loop2"), make("a-loop2", "a", .archive, parent: "a-loop1"),
                make("b-top", "b"), make("b-sent", "b", .sent, parent: "b-top"), make("b-cross", "b", .trash, parent: "a-plain")
            ]
            let held = FolderEdits.holdingSpecial(folders)
            for top in folders {
                let among = folders.filter { $0.account == top.account }
                let expected = among.contains { $0.kind != .other && FolderEdits.isUnder($0, top, among: among) }
                #expect((held[top.account]?.contains(top.id) ?? false) == expected, "\(top.id)")
            }
        }
        try await step("deleting asks first with what would be lost, deletes only on the yes, commits a staged move first and falls back to every Inbox") {
            let old = try folder("Old")
            #expect(await edits.askDelete(old) == .ask(.count(3)))
            #expect(await world.mail.chosenDeletes.isEmpty && app.engineFolders.contains { $0.id == old.id })
            #expect(await edits.askDelete(try folder("Stuff")) == .ask(.unknown))
            let message = await world.mail.add(anna, .inbox)
            app.pendingMail.stage([.move([message], folder: old.id)], hiding: [message], text: "Moved")
            app.open(old.id)
            let asked = await world.engine.commands.count
            #expect(await app.deleteFolder(old) == nil)
            #expect(app.pendingMail.current == nil && app.scope == .allAccounts)
            let order = await world.engine.commands.dropFirst(asked).map(\.command).filter { $0 == "mail.move" || $0 == "mail.folder_delete" }
            #expect(order.first == "mail.move" && order.last == "mail.folder_delete")
            #expect(await world.mail.chosenDeletes == [old.id] && !app.engineFolders.contains { $0.id == old.id })
        }
        try await step("a change waiting for the server blocks the next one, a refusal is shown once and dismissed, and a double pick sends one move") {
            await world.mail.setFolderChangesWait(true)
            let teams = try folder("Teams")
            #expect(edits.actions(for: teams) == [.newSubfolder, .rename, .move, .delete] && app.newFolder(account: anna) != nil)
            guard case .done = await edits.create(named: "Receipts", in: nil, account: anna) else {
                Issue.record("not made")
                return
            }
            #expect(app.isFolderChangeWaiting(anna) && edits.actions(for: teams).isEmpty && app.newFolder(account: anna) == nil)
            #expect(await edits.rename(teams, to: "Squads") != nil)
            await world.mail.takeFolderChanges()
            await world.broadcastFolders(anna)
            try await waitUntil("the change taken") { !app.isFolderChangeWaiting(anna) }
            #expect(edits.actions(for: teams) == [.newSubfolder, .rename, .move, .delete])

            @MainActor func banner() -> AttentionItem? { app.attention(for: anna).first { $0.id == "folders.refused" } }
            await app.updateAttention()
            #expect(banner() == nil)
            await world.mail.addRefusal("r7", account: anna, name: "Receipts")
            await world.broadcastFolders(anna)
            try await waitUntil("the refusal shown") { banner() != nil }
            app.act(on: try #require(banner()))
            try await waitUntil("the refusal dismissed") { banner() == nil }
            #expect(await world.commands("mail.folder_refusal_dismiss").map(\.params) == [["id": "r7"]])

            @MainActor final class Moves {
                var count = 0
                var secondAnswered = false
            }
            let moves = Moves()
            let (answers, answer) = AsyncStream<Void>.makeStream()
            let picking = FolderMovePick { _ in
                moves.count += 1
                for await _ in answers { break }
                return nil
            }
            let first = Task { await picking.pick(nil) }
            try await waitUntil("the first move on its way") { moves.count == 1 }
            let second = Task {
                let moved = await picking.pick(nil)
                moves.secondAnswered = true
                return moved
            }
            try await waitUntil("the second tap turned away, or sent") { moves.secondAnswered || moves.count > 1 }
            answer.finish()
            #expect(try await finished(first).get())
            _ = try await finished(second).get()
            #expect(moves.count == 1)
        }
    }
}
