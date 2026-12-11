// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The drawer: the engine's accounts down the side, their folders as the engine has them.
@MainActor @Suite struct DrawerModelTests {
    /// The engine's accounts of these addresses with their folders.
    @MainActor private struct Drawer {
        let world: MailWorld
        var accounts: [EngineAccount] { world.app.engineAccounts }

        init(_ addresses: [String], _ build: (FakeMailEngine, [String]) async -> Void = { _, _ in }) async throws {
            world = try await MailWorld.make { mail in
                var ids: [String] = []
                for address in addresses { ids.append(await mail.addAccount(address)) }
                await build(mail, ids)
            }
        }

        @MainActor func engineID(_ index: Int) -> String {
            world.app.engineAccounts[index].id
        }
    }

    /// Accounts the app reads again with no broadcast for them (an upgrade's handover brings them
    /// all at once) reach the drawer, which on an iPad stands beside the list and is never opened.
    @Test func accountsReadAgainReachTheDrawerWithoutABroadcast() async throws {
        let drawer = try await Drawer([])
        let app = drawer.world.app
        let model = DrawerModel(app: app, selected: nil)
        #expect(model.accounts.isEmpty)
        _ = await drawer.world.mail.addAccount("anna@example.org")
        await app.reloadEngineAccounts()
        await app.reloadEngineFolders()
        app.engineAnsweredAgain()
        #expect(model.accounts.map(\.address) == ["anna@example.org"])
        #expect(model.sections.last?.folders.contains { $0.kind == .inbox } == true)
    }

    @Test func aMailBroadcastKeepsUnreadCountsCurrent() async throws {
        let drawer = try await Drawer(["anna@example.org"])
        let anna = drawer.engineID(0)
        let inbox = await drawer.world.mail.folder(anna, .inbox)
        let model = DrawerModel(app: drawer.world.app, selected: drawer.accounts[0].id)
        func unread() -> Int? { model.sections.last?.folders.first { $0.id == inbox }?.unread }
        #expect(unread() == 0)
        await drawer.world.broadcast(MailBroadcast(account: anna, folder: inbox, added: ["m9"], threads: ["t9"], unread: 1))
        try await waitUntil { unread() == 1 }
        #expect(unread() == 1)
    }

    /// The engine's work, every account's, reaches the status line's summary as it is told; an
    /// account it says nothing of is at rest.
    @Test func anActivityBroadcastReachesTheStatusLine() async throws {
        let drawer = try await Drawer(["anna@example.org", "bo@example.org"])
        let app = drawer.world.app
        let anna = drawer.engineID(0)
        let other = drawer.engineID(1)
        #expect(app.workSummary == nil)
        await drawer.world.engine.broadcast("activity", .object([
            "account": .string(anna),
            "work": .array([.object(["kind": .string("fetch_ahead"), "done": .number(340), "total": .number(3258)])])
        ]))
        await drawer.world.engine.broadcast("activity", .object([
            "account": .string(other),
            "work": .array([.object(["kind": .string("sync"), "done": .number(10), "total": .number(42)])])
        ]))
        try await waitUntil { app.workSummary?.state == .downloading(done: 350, total: 3300) }
        #expect(app.workSummary?.state == .downloading(done: 350, total: 3300))
        for account in [anna, other] {
            await drawer.world.engine.broadcast("activity", .object(["account": .string(account), "work": .array([])]))
        }
        try await waitUntil { app.workSummary == nil }
        #expect(app.workSummary == nil)
    }

    @Test func favoritesFirstThenFolders() async throws {
        let drawer = try await Drawer(["anna@example.org"]) { mail, ids in
            await mail.addFolder(ids[0], "Receipts")
            await mail.addFolder(ids[0], "Clubs")
        }
        let anna = drawer.engineID(0)
        let inbox = await drawer.world.mail.folder(anna, .inbox)
        let sent = await drawer.world.mail.folder(anna, .sent)
        let model = DrawerModel(app: drawer.world.app, selected: drawer.accounts[0].id)
        await model.setFavorites([sent, inbox])
        #expect(model.sections.map(\.kind) == [.favorites, .account(drawer.accounts[0].id)])
        #expect(model.sections.first?.folders.map(\.id) == [inbox, sent])
        let kinds = model.sections.last?.folders.map(\.kind)
        #expect(kinds == [.inbox, .drafts, .sent, .archive, .trash, .junk, .other, .other])
        #expect(model.sections.last?.folders.suffix(2).map(\.name) == ["Clubs", "Receipts"])
        #expect(await drawer.world.commands("mail.favorite").count == 2)
    }

    @Test func choosingAnAccountInTheRailShowsItsInbox() async throws {
        let drawer = try await Drawer(["anna@example.org", "bo@example.org"])
        let bo = drawer.engineID(1)
        let boInbox = await drawer.world.mail.folder(bo, .inbox)
        let app = drawer.world.app
        app.selectedTab = .calendar
        app.showAccount(bo)
        #expect(app.scope == .folder(boInbox))
        #expect(app.selectedTab == .calendar)
        app.showAccount(nil)
        #expect(app.scope == .allAccounts)
    }

    @Test func allAccountsShowsEveryAccountsFolders() async throws {
        let drawer = try await Drawer(["anna@example.org", "bo@example.org"])
        let model = DrawerModel(app: drawer.world.app, selected: nil)
        #expect(model.sections.map(\.kind) == [.favorites] + drawer.accounts.map { .account($0.id) })
        #expect(model.sections.dropFirst().allSatisfy { $0.folders.count == 6 })
    }

    @Test func editingFavoritesReachesTheEngine() async throws {
        let drawer = try await Drawer(["anna@example.org"])
        let drafts = await drawer.world.mail.folder(drawer.engineID(0), .drafts)
        let model = DrawerModel(app: drawer.world.app, selected: drawer.accounts[0].id)
        await model.setFavorites([drafts])
        let again = DrawerModel(app: drawer.world.app, selected: drawer.accounts[0].id)
        #expect(again.sections.first?.folders.map(\.id) == [drafts])
        await again.setFavorites([])
        #expect(DrawerModel(app: drawer.world.app, selected: drawer.accounts[0].id).sections.first?.folders.isEmpty == true)
    }

    /// Favourites the engine refuses are told to the owner where the drawer is, not dropped.
    @Test func favoritesTheEngineRefusesAreTold() async throws {
        let drawer = try await Drawer(["anna@example.org"])
        let drafts = await drawer.world.mail.folder(drawer.engineID(0), .drafts)
        let model = DrawerModel(app: drawer.world.app, selected: drawer.accounts[0].id)
        await drawer.world.mail.fail("mail.favorite")
        await model.setFavorites([drafts])
        #expect(model.problem != nil)
        await drawer.world.mail.succeed("mail.favorite")
        await model.setFavorites([drafts])
        #expect(model.problem == nil)
    }

    @Test func subfoldersFollowTheirParentOneStepIn() async throws {
        let drawer = try await Drawer(["anna@example.org"]) { mail, ids in
            let bdd = await mail.addFolder(ids[0], "BDD")
            await mail.addFolder(ids[0], "Inbox", parent: bdd)
            await mail.addFolder(ids[0], "Adwise")
            let ekonomi = await mail.addFolder(ids[0], "Ekonomi")
            await mail.addFolder(ids[0], "BDD", parent: ekonomi)
        }
        let model = DrawerModel(app: drawer.world.app, selected: drawer.accounts[0].id)
        let rows = model.editableFolders.last?.folders.filter { $0.kind == .other }.map { ($0.name, model.depth($0)) }
        #expect(rows?.map(\.0) == ["Adwise", "BDD", "Inbox", "Ekonomi", "BDD"])
        #expect(rows?.map(\.1) == [0, 0, 1, 0, 1])
    }

    @Test func aFolderStartsFoldedAndUnfoldsOneLevel() async throws {
        let drawer = try await Drawer(["anna@example.org"]) { mail, ids in
            let bdd = await mail.addFolder(ids[0], "BDD")
            let inbox = await mail.addFolder(ids[0], "Inbox", parent: bdd)
            await mail.addFolder(ids[0], "Old", parent: inbox)
        }
        let model = DrawerModel(app: drawer.world.app, selected: drawer.accounts[0].id)
        let bdd = try #require(model.sections.last?.folders.first { $0.name == "BDD" })
        #expect(model.hasSubfolders(bdd))
        #expect(model.isCollapsed(bdd))
        #expect(model.sections.last?.folders.contains { $0.parent == bdd.id } == false)
        model.toggle(bdd)
        #expect(!model.isCollapsed(bdd))
        #expect(model.sections.last?.folders.filter { $0.kind == .other }.map(\.name) == ["BDD", "Inbox"])
        model.toggle(bdd)
        #expect(model.sections.last?.folders.contains { $0.parent == bdd.id } == false)
    }

    @Test func revealingAFolderUnfoldsWhatItLiesUnder() async throws {
        var old = ""
        let drawer = try await Drawer(["anna@example.org"]) { mail, ids in
            let bdd = await mail.addFolder(ids[0], "BDD")
            let inbox = await mail.addFolder(ids[0], "Inbox", parent: bdd)
            old = await mail.addFolder(ids[0], "Old", parent: inbox)
            await mail.addFolder(ids[0], "Sent", parent: bdd)
            let ekonomi = await mail.addFolder(ids[0], "Ekonomi")
            await mail.addFolder(ids[0], "2025", parent: ekonomi)
        }
        let model = DrawerModel(app: drawer.world.app, selected: drawer.accounts[0].id)
        model.reveal(old)
        let shown = model.sections.last?.folders.filter { $0.kind == .other }.map(\.name)
        #expect(shown == ["BDD", "Inbox", "Old", "Sent", "Ekonomi"])
    }

    @Test func aFolderUnderTheInboxStaysAtTheTop() async throws {
        let drawer = try await Drawer(["anna@example.org"]) { mail, ids in
            await mail.addFolder(ids[0], "Clubs", parent: await mail.folder(ids[0], .inbox))
        }
        let model = DrawerModel(app: drawer.world.app, selected: drawer.accounts[0].id)
        let clubs = try #require(model.sections.last?.folders.first { $0.name == "Clubs" })
        #expect(model.depth(clubs) == 0)
    }

    @Test func aFolderFoldsAwayItsSubfoldersAtAnyDepth() async throws {
        var chain: [String] = []
        let drawer = try await Drawer(["anna@example.org"]) { mail, ids in
            var parent: String?
            for level in 0..<20 {
                parent = await mail.addFolder(ids[0], "L\(level)", parent: parent)
                chain.append(parent ?? "")
            }
        }
        let model = DrawerModel(app: drawer.world.app, selected: drawer.accounts[0].id)
        model.reveal(chain[18])
        #expect(model.sections.last?.folders.contains { $0.id == chain[18] } == true)
        #expect(model.sections.last?.folders.contains { $0.id == chain[19] } == false)
    }

    @Test func favoritesWithTheSameNameNameTheirAccount() async throws {
        let drawer = try await Drawer(["anna@example.org", "bo@example.org"])
        let mail = drawer.world.mail
        let annaInbox = await mail.folder(drawer.engineID(0), .inbox)
        let boInbox = await mail.folder(drawer.engineID(1), .inbox)
        let sent = await mail.folder(drawer.engineID(0), .sent)
        let model = DrawerModel(app: drawer.world.app, selected: nil)
        await model.setFavorites([annaInbox, boInbox, sent])
        let folders = drawer.world.app.engineFolders
        let folder = { (id: String) in folders.first { $0.id == id } }
        #expect(model.accountNameBelow(try #require(folder(annaInbox))) == "anna@example.org")
        #expect(model.accountNameBelow(try #require(folder(boInbox))) == "bo@example.org")
        #expect(model.accountNameBelow(try #require(folder(sent))) == nil)
    }
}
