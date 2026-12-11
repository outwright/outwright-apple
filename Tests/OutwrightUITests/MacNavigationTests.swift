// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import Foundation
import Observation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightUI

/// The Mac window's sidebar: one section at a time, each keeping what was chosen in it.
@MainActor @Suite struct MacNavigationTests {
    private func navigation(_ world: MailWorld) -> MacNavigation {
        let app = world.app
        app.capabilities = .mac
        return MacNavigation(
            app: app, drawer: DrawerModel(app: app, selected: nil), calendar: CalendarModel(app: app),
            contacts: ContactsModel(app: app))
    }

    @Test func selectingASectionKeepsEachSectionsOwnSelection() async throws {
        var account = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            await mail.addFolder(account, "Receipts")
        }
        let receipts = try #require(world.app.engineFolders.first { $0.name == "Receipts" })
        let navigation = navigation(world)
        navigation.select(folder: receipts.id)
        navigation.select(section: .contacts)
        navigation.bookSelection = "book-1"
        navigation.select(section: .calendar)
        #expect(navigation.section == .calendar)
        // The mail list is not touched by the calendar's or the contacts' choice.
        #expect(navigation.folder == receipts.id)
        navigation.select(section: .mail)
        #expect(navigation.section == .mail)
        #expect(navigation.folder == receipts.id)
        #expect(navigation.sidebarSelection == .folder(receipts.id))
        navigation.select(section: .contacts)
        #expect(navigation.bookSelection == "book-1")
    }

    @Test func aFolderDeletedElsewhereFallsBackToTheInbox() async throws {
        var account = ""
        var receipts = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            receipts = await mail.addFolder(account, "Receipts")
        }
        let inbox = await world.mail.folder(account, .inbox)
        let navigation = navigation(world)
        navigation.select(folder: receipts)
        #expect(navigation.folder == receipts)
        await world.mail.removeFolder(receipts)
        await world.broadcastFolders(account)
        try await waitUntil { navigation.folder != receipts }
        #expect(navigation.folder == inbox)
        #expect(navigation.sidebarSelection == .folder(inbox))
    }

    @Test func anAccountWithNoFoldersShowsNothingSelected() async throws {
        var account = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            await mail.removeFolders(of: account)
        }
        let navigation = navigation(world)
        #expect(navigation.sidebarSelection == nil)
        // The account is still listed, with no folder under it.
        #expect(navigation.mailGroups.map(\.account.id) == [account])
        #expect(navigation.mailGroups.first?.folders.isEmpty == true)
        // Choosing a folder that is not there changes nothing.
        navigation.select(folder: "f-none")
        #expect(navigation.sidebarSelection == nil)
    }

    @Test func subfoldersStandUnderTheirParent() async throws {
        var account = ""
        var projects = ""
        var plans = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            projects = await mail.addFolder(account, "Projects")
            plans = await mail.addFolder(account, "Plans", parent: projects)
            await mail.addFolder(account, "Drafts 2", parent: plans)
        }
        let navigation = navigation(world)
        let tree = try #require(navigation.mailGroups.first?.folders)
        let top = try #require(tree.first { $0.id == projects })
        #expect(top.children?.map(\.id) == [plans])
        #expect(top.children?.first?.children?.map(\.folder.name) == ["Drafts 2"])
        // A folder with none under it has no disclosure.
        #expect(tree.first { $0.folder.kind == .inbox }?.children == nil)
        #expect(!tree.contains { $0.id == plans })
    }

    @Test func theWindowTitleNamesTheFolderAndItsUnreadCount() async throws {
        var account = ""
        var receipts = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            receipts = await mail.addFolder(account, "Receipts")
        }
        let navigation = navigation(world)
        // Every inbox: all the inboxes' unread together.
        let inbox = await world.mail.folder(account, .inbox)
        await world.broadcast(
            MailBroadcast(account: account, folder: inbox, added: ["m1"], threads: ["t1"], unread: 3))
        try await waitUntil { navigation.title.unread == 3 }
        #expect(navigation.title == MacWindowTitle(name: L10n.string("Inbox"), unread: 3))
        navigation.select(folder: receipts)
        await world.broadcast(
            MailBroadcast(account: account, folder: receipts, added: ["m2"], threads: ["t2"], unread: 2))
        try await waitUntil { navigation.title.unread == 2 }
        #expect(navigation.title == MacWindowTitle(name: "Receipts", unread: 2))
        // Sent and Deleted count nothing as unread, as their rows in the sidebar show none.
        let trash = await world.mail.folder(account, .trash)
        await world.broadcast(
            MailBroadcast(account: account, folder: trash, added: ["m3"], threads: ["t3"], unread: 4))
        navigation.select(folder: trash)
        #expect(navigation.title.unread == 0)
        navigation.select(section: .calendar)
        #expect(navigation.title.unread == 0)
        #expect(navigation.title.name != "Receipts")
    }

    // MARK: The sidebar's folders follow every change

    private func inboxRow(_ navigation: MacNavigation) -> MailFolder? {
        navigation.mailGroups.first?.folders.first { $0.folder.kind == .inbox }?.folder
    }

    /// The count the Inbox's row shows.
    private func inboxCount(_ navigation: MacNavigation) -> Int? {
        inboxRow(navigation).map(navigation.unread)
    }

    @Test func theSidebarFollowsAFolderMadeOnTheServer() async throws {
        var account = ""
        let world = try await MailWorld.make { mail in account = await mail.addAccount("anna@example.org") }
        let navigation = navigation(world)
        #expect(navigation.mailGroups.first?.folders.contains { $0.folder.name == "Receipts" } == false)
        await world.mail.addFolder(account, "Receipts")
        await world.broadcastFolders(account)
        try await waitUntil { navigation.mailGroups.first?.folders.contains { $0.folder.name == "Receipts" } == true }
        #expect(navigation.mailGroups.first?.folders.contains { $0.folder.name == "Receipts" } == true)
    }

    @Test func theSidebarFollowsUnreadCounts() async throws {
        var account = ""
        let world = try await MailWorld.make { mail in account = await mail.addAccount("anna@example.org") }
        let navigation = navigation(world)
        #expect(navigation.inboxesUnread == 0)
        #expect(inboxCount(navigation) == 0)
        let inbox = await world.mail.folder(account, .inbox)
        await world.broadcast(MailBroadcast(account: account, folder: inbox, added: ["m1"], threads: ["t1"], unread: 5))
        try await waitUntil { navigation.inboxesUnread == 5 }
        #expect(navigation.inboxesUnread == 5)
        #expect(inboxCount(navigation) == 5)
    }

    @Test func theSidebarCountsLessAStagedMoveAndBackOnUndo() async throws {
        var account = ""
        let world = try await MailWorld.make { mail in account = await mail.addAccount("anna@example.org") }
        let app = world.app
        app.capabilities = .mac
        let navigation = MacNavigation(app: app, drawer: DrawerModel(app: app, selected: nil, pending: app.pendingMail))
        let inbox = await world.mail.folder(account, .inbox)
        await world.broadcast(MailBroadcast(account: account, folder: inbox, added: ["m1"], threads: ["t1"], unread: 3))
        try await waitUntil { navigation.inboxesUnread == 3 }
        #expect(inboxCount(navigation) == 3)
        app.pendingMail.stage([.archive(["m1"])], hiding: ["m1"], text: "Archived", unread: [inbox: 1])
        #expect(navigation.inboxesUnread == 2)
        #expect(inboxCount(navigation) == 2)
        app.pendingMail.undo()
        #expect(navigation.inboxesUnread == 3)
        #expect(inboxCount(navigation) == 3)
    }

    @Test func theSidebarFollowsFavourites() async throws {
        var receipts = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            receipts = await mail.addFolder(account, "Receipts")
        }
        let drawer = DrawerModel(app: world.app, selected: nil)
        let navigation = MacNavigation(app: world.app, drawer: drawer)
        func row() -> MailFolder? { navigation.mailGroups.first?.folders.first { $0.id == receipts }?.folder }
        #expect(row()?.favorite == false)
        await drawer.setFavorites([receipts])
        #expect(row()?.favorite == true)
        #expect(navigation.favorites.map(\.id) == [receipts])
        await drawer.setFavorites([])
        #expect(row()?.favorite == false)
    }

    @Test func theSidebarFollowsTheChosenAccount() async throws {
        var anna = ""
        var bo = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            bo = await mail.addAccount("bo@example.org")
        }
        let drawer = DrawerModel(app: world.app, selected: nil)
        let navigation = MacNavigation(app: world.app, drawer: drawer)
        let inbox = await world.mail.folder(bo, .inbox)
        await world.broadcast(MailBroadcast(account: bo, folder: inbox, added: ["m1"], threads: ["t1"], unread: 2))
        try await waitUntil { navigation.inboxesUnread == 2 }
        func shown() -> [String] { navigation.mailGroups.filter { !$0.folders.isEmpty }.map(\.account.id) }
        #expect(shown() == [anna, bo])
        // One account chosen: only its folders, and only its Inbox counted.
        drawer.selected = anna
        #expect(shown() == [anna])
        #expect(navigation.inboxesUnread == 0)
        drawer.selected = nil
        #expect(shown() == [anna, bo])
        #expect(navigation.inboxesUnread == 2)
    }

    @Test func theSidebarFollowsAnAccountAddedAndRemoved() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in anna = await mail.addAccount("anna@example.org") }
        let app = world.app
        let navigation = MacNavigation(app: app, drawer: DrawerModel(app: app, selected: nil))
        #expect(navigation.mailGroups.map(\.account.id) == [anna])
        let bo = await world.mail.addAccount("bo@example.org")
        await app.reloadEngineAccounts()
        await app.reloadEngineFolders()
        app.engineAnsweredAgain()
        #expect(navigation.mailGroups.map(\.account.id) == [anna, bo])
        #expect(navigation.mailGroups.last?.folders.contains { $0.folder.kind == .inbox } == true)
        await world.mail.removeAccount(bo)
        await app.reloadEngineAccounts()
        await app.reloadEngineFolders()
        app.engineAnsweredAgain()
        #expect(navigation.mailGroups.map(\.account.id) == [anna])
    }

    /// A reload that changed the folders redraws what reads the sidebar's tree.
    @Test func aReloadRedrawsWhatReadsTheSidebarsFolders() async throws {
        var account = ""
        let world = try await MailWorld.make { mail in account = await mail.addAccount("anna@example.org") }
        let drawer = DrawerModel(app: world.app, selected: nil)
        let navigation = MacNavigation(app: world.app, drawer: drawer)
        _ = navigation.mailGroups
        let changed = Mutex(false)
        withObservationTracking {
            _ = navigation.mailGroups
            _ = navigation.inboxesUnread
        } onChange: {
            changed.withLock { $0 = true }
        }
        await world.mail.addFolder(account, "Receipts")
        await world.app.reloadEngineFolders()
        drawer.reload()
        #expect(changed.withLock { $0 })
    }

    /// A count that changes redraws that count alone: the tree, the favourites and the highlighted row
    /// are not drawn again, nor is another folder's count.
    @Test func aCountChangeRedrawsOnlyThatCount() async throws {
        var account = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            await mail.addFolder(account, "Receipts")
        }
        let navigation = navigation(world)
        let inbox = await world.mail.folder(account, .inbox)
        let receipts = try #require(world.app.engineFolders.first { $0.name == "Receipts" })
        navigation.select(folder: receipts.id)
        let inboxFolder = try #require(inboxRow(navigation))
        let tree = Mutex(false)
        withObservationTracking {
            _ = navigation.mailGroups
            _ = navigation.favorites
            _ = navigation.hasInbox
            _ = navigation.sidebarSelection
            _ = navigation.unread(receipts)
        } onChange: {
            tree.withLock { $0 = true }
        }
        let count = Mutex(false)
        withObservationTracking {
            _ = navigation.unread(inboxFolder)
        } onChange: {
            count.withLock { $0 = true }
        }
        await world.broadcast(MailBroadcast(account: account, folder: inbox, added: ["m1"], threads: ["t1"], unread: 5))
        try await waitUntil { navigation.unread(inboxFolder) == 5 }
        #expect(navigation.unread(inboxFolder) == 5)
        #expect(count.withLock { $0 })
        #expect(!tree.withLock { $0 })
    }
}
#endif
