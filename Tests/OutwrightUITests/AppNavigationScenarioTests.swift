// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

#if os(macOS)
    import AppKit
#endif

/// Where the owner is and how the screens follow: search beside the list or over it, a folder,
/// a message or an event asked for, Drafts, settings, a compose asked for while another is open,
/// sheets that a page waits for, the sidebar, and the selection a list keeps; and what the
/// message actions allow and what the screens keep while the engine is away.
@MainActor @Suite struct AppNavigationScenarioTests {
    @Test(.scenario) func movingAboutTheApp() async throws {
        var made = ("", "")
        let world = try await MailWorld.make { mail in
            let anna = await mail.addAccount("anna@example.org")
            let bo = await mail.addAccount("bo@example.org")
            made = (anna, bo)
        }
        defer { world.close() }
        let (anna, bo) = made
        let app = world.app

        try await step("a search result opens beside the search in columns and closes the cover on a phone, and narrowing moves the search to the cover") {
            app.searchInColumns = true
            app.isSearching = true
            app.openSearchResult("m4")
            #expect(app.searchSelection == "m4" && app.isSearching && app.messageToOpen == nil)
            app.searchText = "invoice"
            app.searchInColumns = false
            #expect(app.isSearching && app.searchText == "invoice" && app.searchSelection == nil && app.messageToOpen == "m4")
            app.messageToOpen = nil
            app.openSearchResult("m5")
            #expect(!app.isSearching && app.messageToOpen == "m5")
            app.messageToOpen = nil
        }
        try await step("searching from another tab opens mail, keeps its model across a resize, lets it go when closed and starts with the query") {
            app.searchInColumns = true
            app.selectedTab = .calendar
            app.startSearch()
            #expect(app.selectedTab == .mail && app.isSearching)
            let model = try #require(app.search)
            app.searchInColumns = false
            #expect(app.search === model)
            app.isSearching = false
            #expect(app.search == nil)
            app.searchText = "invoice"
            app.isSearching = true
            #expect(app.search?.query == "invoice")
            app.isSearching = false
            app.searchText = ""
        }
        try await step("a folder chosen or a message opened during search in the columns ends it, and choosing the same folder again is still a choice") {
            app.searchInColumns = true
            app.startSearch()
            app.open("f3")
            #expect(!app.isSearching && app.scope == .folder("f3"))
            let before = app.foldersChosen
            app.open("f3")
            #expect(app.foldersChosen != before)
            app.startSearch()
            app.messageToOpen = "m4"
            #expect(!app.isSearching && app.messageToOpen == "m4")
            app.messageToOpen = nil
            app.selectedTab = .calendar
            app.open("f1")
            #expect(app.selectedTab == .mail)
            app.selectedTab = .contacts
            app.openAllInboxes()
            #expect(app.selectedTab == .mail)
        }
        try await step("an event asked for opens over the search in columns, waits for the cover to close, and closes the drawer or waits for its sheet") {
            app.searchInColumns = true
            app.isSearching = true
            let request = EventRequest(event: "e1", occurrence: nil)
            app.pendingEvent = request
            app.searchHandedOver()
            #expect(app.eventToShow == request && app.isSearching)
            app.eventToShow = nil
            app.searchInColumns = false
            app.pendingEvent = request
            app.searchHandedOver()
            #expect(!app.isSearching && app.eventToShow == nil)
            app.isDrawerOpen = true
            app.showEvent(request)
            #expect(!app.isDrawerOpen)
            app.eventToShow = nil
            app.pendingEvent = nil
            app.isDrawerOpen = true
            app.localSheet(UUID(), isOpen: true, inDrawer: true)
            app.showEvent(request)
            #expect(app.eventToShow == nil)
            app.drawerClosed()
            #expect(app.eventToShow != nil)
            app.eventToShow = nil
        }
        try await step("Drafts opens the account in view's and closing returns to where the owner was, and a folder closes the drawer") {
            app.scope = .allAccounts
            app.openDrafts()
            #expect(app.scope == .folder(await world.mail.folder(anna, .drafts)))
            #expect(app.isInDrafts)
            app.closeDrafts()
            #expect(app.scope == .allAccounts, "back to every account's Inbox, where Drafts was opened from")
            app.scope = .folder(await world.mail.folder(bo, .inbox))
            app.openDrafts()
            #expect(app.scope == .folder(await world.mail.folder(bo, .drafts)))
            let sent = await world.mail.folder(anna, .sent)
            app.open(sent)
            app.openDrafts()
            app.closeDrafts()
            #expect(app.scope == .folder(sent))
            app.open(await world.mail.folder(anna, .drafts))
            app.closeDrafts()
            #expect(app.scope == .folder(await world.mail.folder(anna, .inbox)), "Drafts opened from the drawer goes to its Inbox")
            app.isDrawerOpen = true
            app.open(sent)
            #expect(!app.isDrawerOpen && app.engineAccountInView?.id == anna)
        }
        try await step("settings open at an account or at the list, again when asked while open, and a problem of a removed account opens the list") {
            app.showSettings(account: anna)
            #expect(app.isShowingSettings && app.settingsAccount == anna)
            let asked = app.settingsSheetRequests
            app.showSettings(account: bo)
            #expect(app.settingsAccount == bo && app.settingsSheetRequests != asked)
            app.isShowingSettings = false
            app.showSettings(account: nil)
            #expect(app.isShowingSettings && app.settingsAccount == nil)
            app.isShowingSettings = false
            app.act(on: AttentionItem(AccountProblem(account: "gone", problem: .unreachable)))
            #expect(app.isShowingSettings && app.settingsAccount == nil)
            app.isShowingSettings = false
        }
        try await step("a compose asked for while another is open waits for it, and carries its kind") {
            app.compose(.reply("m4"))
            #expect(app.composeRequest?.kind == .reply("m4"))
            app.compose(.to(MailAddress(name: nil, email: "bo@example.org")))
            #expect(app.composeRequest?.kind == .reply("m4"), "the open message is not swapped away")
            app.composeRequest = nil
            app.openPending()
            #expect(app.composeRequest?.kind == .to(MailAddress(name: nil, email: "bo@example.org")))
            app.composeRequest = nil
        }
        try await step("a compose sheet that goes with an unkept draft is said without holding what waits, and one that went after a send says nothing") {
            let rig = try await ComposeRig.make { await $0.failWrites(["no_folder"]) }
            let model = try await rig.model()
            model.subject = "Kept?"
            app.composeRequest = ComposeRequest(kind: .new)
            app.pendingPerson = PersonRequest(address: MailAddress(email: "bo@example.org"))
            app.composeRequest = nil
            app.openPending()
            app.composeGone(model)
            try await waitUntil("the banner") { app.draftNotKept != nil }
            #expect(app.draftNotKept == .noDraftsFolder && app.personToShow != nil)
            app.pendingCompose = ComposeRequest(kind: .new)
            app.openPending()
            #expect(app.composeRequest != nil && app.draftNotKept == .noDraftsFolder)
            app.composeRequest = nil
            app.draftNotKept = nil

            let sent = try await ComposeRig.make { await $0.failWrites(["no_folder"]) }
            let gone = try await sent.model()
            gone.subject = "Gone"
            gone.discard()
            await app.composeGone(gone).value
            #expect(app.draftNotKept == nil)
            #expect(await sent.writes().isEmpty)
        }
        try await step("the sending toast goes once the send is tried") {
            await app.sent(from: anna)
            #expect(app.sending == nil)
            #expect(await world.commands("sync.refresh").last?.params == ["area": "mail", "account": anna])
        }
        try await step("what a module shows in the phone's Settings reaches the app, so a row that opens one of its screens is there") {
            #if os(macOS)
                // An app of its own: a sheet an earlier step left asked for would stand in the way.
                let world = try await MailWorld.make { mail in _ = await mail.addAccount("anna@example.org") }
                defer { world.close() }
                let app = world.app
                let shown = ReachingBanner()
                app.modules.settingsBanners = [shown]
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 400, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = NSHostingView(rootView: RootView(app: app))
                window.contentView?.layoutSubtreeIfNeeded()
                app.isShowingSettings = true
                try await waitUntil("Settings drawn") { shown.reached != nil }
                #expect(shown.reached == true)
                app.isShowingSettings = false
                window.close()
            #endif
        }
        try await step("a page asked for in the Mac's Settings opens in place, its ask taken, and ‹ goes back from it") {
            #if os(macOS)
                let navigator = SettingsNavigator()
                var asked: String? = "page"
                let page = Color.clear
                    .pageDestination(item: Binding(get: { asked }, set: { asked = $0 })) { _ in Color.clear }
                    .environment(\.settingsNavigator, navigator)
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = NSHostingView(rootView: page)
                window.contentView?.layoutSubtreeIfNeeded()
                try await waitUntil("the page open in place") { navigator.history.path.count == 1 }
                #expect(asked == nil)
                #expect(navigator.canGoBack && !navigator.canGoForward)
                // A page that can't be left (a restore under way) holds ‹ and ›, and lets go when it can.
                var holding = true
                let held = Color.clear
                    .holdsPage(holding)
                    .environment(\.settingsNavigator, navigator)
                let heldWindow = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
                heldWindow.isReleasedWhenClosed = false
                heldWindow.contentView = NSHostingView(rootView: held)
                heldWindow.contentView?.layoutSubtreeIfNeeded()
                try await waitUntil("the page holds the window") { navigator.held }
                navigator.back()
                #expect(navigator.history.path.count == 1 && !navigator.canGoBack)
                holding = false
                heldWindow.contentView = NSHostingView(rootView: Color.clear.holdsPage(holding)
                    .environment(\.settingsNavigator, navigator))
                heldWindow.contentView?.layoutSubtreeIfNeeded()
                try await waitUntil("the page lets go") { !navigator.held }
                withExtendedLifetime(heldWindow) {}
                navigator.back()
                #expect(navigator.history.path.isEmpty && navigator.canGoForward)
                withExtendedLifetime(window) {}
            #endif
        }
    }

    @Test(.scenario) func theLayoutTheSelectionAndTheActions() async throws {
        try await step("the layout follows the size classes, and the sidebar the width, the owner's choice and the expanded message") {
            #expect(WideLayout.of(width: .compact, height: .regular) == .column)
            #expect(WideLayout.of(width: nil, height: nil) == .column)
            #expect(WideLayout.of(width: .regular, height: .compact) == .panes)
            #expect(WideLayout.of(width: .regular, height: .regular) == .sidebar)
            #expect(SidebarState().visibility(.sidebar, width: 1366) == .all)
            #expect(SidebarState().visibility(.sidebar, width: 1100) == .all)
            #expect(SidebarState().visibility(.sidebar, width: 1032) == .doubleColumn)
            #expect(SidebarState(choice: true).visibility(.sidebar, width: 1032) == .all)
            #expect(SidebarState(choice: false).visibility(.sidebar, width: 1366) == .doubleColumn)
            for choice in [nil, true, false] as [Bool?] {
                #expect(SidebarState(choice: choice).visibility(.panes, width: 932) == .doubleColumn)
            }
            let expanded = SidebarState(isExpanded: true)
            #expect(expanded.visibility(.panes, width: 932) == .detailOnly)
            #expect(expanded.visibility(.sidebar, width: 1032) == .detailOnly && expanded.visibility(.sidebar, width: 1366) == .detailOnly)
            #expect(expanded.visibility(.panes, width: 932, expands: false) == .doubleColumn)
            #expect(expanded.visibility(.sidebar, width: 1366, expands: false) == .all)
        }
        try await step("the system's button and the avatar are remembered, a folder closes an overlaid sidebar only, and a new size class forgets the choice") {
            var state = SidebarState(isExpanded: true)
            state.apply(.all, layout: .sidebar, width: 1032)
            #expect(state.choice == true && !state.isExpanded)
            state.apply(.doubleColumn, layout: .sidebar, width: 1366)
            #expect(state.choice == false)
            state.apply(.detailOnly, layout: .sidebar, width: 1366)
            #expect(state.isExpanded)
            var overlaid = SidebarState(choice: true)
            overlaid.folderChosen(width: 1032)
            #expect(overlaid.visibility(.sidebar, width: 1032) == .doubleColumn)
            var pinned = SidebarState()
            pinned.folderChosen(width: 1366)
            #expect(pinned.visibility(.sidebar, width: 1366) == .all)
            var resized = SidebarState(choice: false, isExpanded: true)
            resized.layoutChanged()
            #expect(resized.choice == nil && !resized.isExpanded)
            var avatar = SidebarState()
            avatar.toggle(.sidebar, width: 1032)
            #expect(avatar.visibility(.sidebar, width: 1032) == .all)
            avatar.toggle(.sidebar, width: 1032)
            #expect(avatar.visibility(.sidebar, width: 1032) == .doubleColumn && avatar.visibility(.sidebar, width: 1366) == .all)
            var shown = SidebarState()
            shown.toggle(.sidebar, width: 1366)
            #expect(shown.visibility(.sidebar, width: 1366) == .doubleColumn)
            var back = SidebarState(isExpanded: true)
            back.toggle(.sidebar, width: 1366)
            #expect(back.visibility(.sidebar, width: 1366) == .all)
            var dismissed = SidebarState(choice: true)
            dismissed.apply(.doubleColumn, layout: .sidebar, width: 1032)
            #expect(dismissed.choice == nil && dismissed.visibility(.sidebar, width: 1366) == .all)
            var contacts = SidebarState()
            contacts.apply(.detailOnly, layout: .sidebar, width: 1366, expands: false)
            #expect(!contacts.isExpanded)
        }
        try await step("two columns show the sidebar where three would, ignore the expanded message and remember hiding it") {
            #expect(SidebarState().twoColumnVisibility(.sidebar, width: 1366) == .all)
            #expect(SidebarState().twoColumnVisibility(.sidebar, width: 1032) == .detailOnly)
            #expect(SidebarState(choice: true).twoColumnVisibility(.sidebar, width: 1032) == .all)
            #expect(SidebarState(isExpanded: true).twoColumnVisibility(.sidebar, width: 1366) == .all)
            var hiding = SidebarState()
            hiding.toggle(.sidebar, width: 1032, twoColumns: true)
            hiding.toggle(.sidebar, width: 1032, twoColumns: true)
            #expect(hiding.twoColumnVisibility(.sidebar, width: 1032) == .detailOnly && hiding.twoColumnVisibility(.sidebar, width: 1366) == .all)
            var applied = SidebarState(isExpanded: true)
            applied.applyTwoColumn(.detailOnly, width: 1366)
            #expect(applied.choice == false && applied.isExpanded)
            applied.applyTwoColumn(.all, width: 1032)
            #expect(applied.choice == true)
            var avatar = SidebarState(isExpanded: true)
            avatar.toggle(.sidebar, width: 1366, twoColumns: true)
            #expect(avatar.twoColumnVisibility(.sidebar, width: 1366) == .detailOnly)
            var dismissed = SidebarState(choice: true)
            dismissed.applyTwoColumn(.detailOnly, width: 1032)
            #expect(dismissed.twoColumnVisibility(.sidebar, width: 1366) == .all)
        }
        try await step("a list keeps its selection, moves to the neighbour when it leaves, and carries it across the width") {
            #expect(PaneSelection.following(2, old: [1, 2, 3], new: [1, 2, 3, 4]) == 2)
            #expect(PaneSelection.following(2, old: [1, 2, 3], new: [1, 3]) == 3)
            #expect(PaneSelection.following(2, old: [1, 2, 3, 4], new: [1, 4]) == 4)
            #expect(PaneSelection.following(3, old: [1, 2, 3], new: [1, 2]) == 2)
            #expect(PaneSelection.following(1, old: [1], new: [Int]()) == nil)
            #expect(PaneSelection.following(9, old: [1, 2], new: [1, 2, 3]) == 9)
            #expect(PaneSelection.following(nil as Int?, old: [1, 2], new: [1]) == nil)
            let wide = PaneSelection.carry(path: [7], selected: nil as Int?, wide: true)
            #expect(wide.path.isEmpty && wide.selected == 7)
            #expect(PaneSelection.carry(path: [Int](), selected: 7, wide: true).selected == nil)
            let narrow = PaneSelection.carry(path: [Int](), selected: 7, wide: false)
            #expect(narrow.path == [7] && narrow.selected == nil)
            #expect(PaneSelection.carry(path: [Int](), selected: nil as Int?, wide: false).path.isEmpty)
        }
        try await step("something pushed covers the list until it comes back, and a tab returning does not bring it") {
            #expect(!PushedList.covers(path: [Int](), listInView: false) && !PushedList.covers(path: [Int](), listInView: true))
            #expect(PushedList.covers(path: [1], listInView: false) && !PushedList.covers(path: [1], listInView: true))
            #expect(PushedList.covers(path: [1], listInView: PushedList.inViewOnAppear(path: [1], tabReturning: true)))
            #expect(!PushedList.covers(path: [1], listInView: PushedList.inViewOnAppear(path: [1], tabReturning: false)))
            #expect(PushedList.inViewOnAppear(path: [Int](), tabReturning: true) && PushedList.inViewOnAppear(path: [Int](), tabReturning: false))
        }
        try await step("the message actions allow what the selection allows: nothing, a message, a draft, a thread, several rows, and blocking never mail of the owner's") {
            func message(_ id: String, folder: String = "inbox", minutes: Double = 0, unread: Bool = false, from: String = "anna@example.org") -> MailRow {
                MailRow(
                    id: id, thread: "t1", account: "a1", folder: folder, date: Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60),
                    from: MailAddress(email: from), unread: unread)
            }
            let none = MailActions(selection: .none)
            #expect(!none.canReply && !none.canReplyAll && !none.canForward && !none.canDelete && !none.canArchive)
            #expect(!none.canMarkRead && !none.canMarkUnread && none.replyTarget == nil && !none.canBlock)
            let one = MailActions(selection: MailSelection(conversation: [message("m1")]))
            #expect(one.canReply && one.canReplyAll && one.canForward && one.canDelete && one.canArchive && one.replyTarget == "m1")
            #expect(!one.canMarkRead && one.canMarkUnread)
            let unread = MailActions(selection: MailSelection(conversation: [message("m1", unread: true)]))
            #expect(unread.canMarkRead && !unread.canMarkUnread)
            let draft = MailActions(selection: MailSelection(conversation: [message("m9", folder: "drafts")], draftFolders: ["drafts"]))
            #expect(!draft.canReply && !draft.canReplyAll && !draft.canForward && draft.replyTarget == nil && draft.canDelete)
            let thread = MailActions(selection: MailSelection(
                conversation: [message("m3", minutes: 2), message("m1"), message("m2", minutes: 1), message("m4", folder: "drafts", minutes: 3)],
                draftFolders: ["drafts"]))
            #expect(thread.replyTarget == "m3" && thread.canReply && thread.canForward)
            let rows = MailActions(selection: MailSelection(rows: [message("m1", unread: true), message("m2")]))
            #expect(!rows.canReply && !rows.canForward && rows.canDelete && rows.canArchive && rows.canMarkRead)
            let own: Set = ["me@example.org"]
            #expect(MailActions(selection: MailSelection(
                conversation: [message("m1"), message("m2", minutes: 1, from: "Me@Example.org")], ownAddresses: own)).canBlock)
            #expect(!MailActions(selection: MailSelection(conversation: [message("m1", folder: "junk")], junkFolders: ["junk"], ownAddresses: own)).canBlock)
            #expect(!MailActions(selection: MailSelection(conversation: [message("m2", from: "me@example.org")], ownAddresses: own)).canBlock)
            #expect(!MailActions(selection: MailSelection(rows: [message("m1"), message("m3", from: "bo@example.org")], ownAddresses: own)).canBlock)
        }
        try await step("a conversation answered, flagged, read, moved or deleted acts on its newest message, and a delete in Trash asks first") {
            var ids: [String] = []
            let world = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
                let anna = await mail.addAccount("anna@example.org")
                for _ in 0..<2 { ids.append(await mail.add(anna, thread: "t")) }
            }
            defer { world.close() }
            let model = ThreadModel(app: world.app, message: ids[1])
            await model.open()
            await model.settled()
            #expect(model.perform(.reply) == .done && model.perform(.forward) == .done)
            #expect(world.app.composeWindows.map(\.kind) == [.reply(ids[1]), .forward(ids[1])])
            #expect(model.perform(.flag) == .done && model.perform(.markRead) == .done)
            await model.settled()
            try await world.until { await world.mail.message(ids[1])?.flagged == true }
            #expect(await world.mail.message(ids[1])?.unread == false)
            #expect(model.perform(.move) == .picksFolder)
            #expect(model.perform(.markUnread) == .backToList)
            #expect(model.perform(.delete) == .done && world.app.pendingMail.current != nil)
            world.app.pendingMail.undo()
            #expect(model.perform(.archive) == .done && world.app.pendingMail.current != nil)
            world.app.pendingMail.undo()
            await world.mail.fail("mail.mark")
            #expect(model.perform(.markUnread) == .backToList)
            await model.settled()
            #expect(world.app.pendingMail.failed)

            var trash: [String] = []
            let inTrash = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
                let anna = await mail.addAccount("anna@example.org")
                for _ in 0..<2 { trash.append(await mail.add(anna, .trash, thread: "t")) }
            }
            defer { inTrash.close() }
            let bin = ThreadModel(app: inTrash.app, message: trash[1])
            await bin.open()
            await bin.settled()
            #expect(bin.perform(.delete) == .asksDeleteForGood && inTrash.app.pendingMail.current == nil)
            #expect(await inTrash.commands("mail.change").isEmpty)
            var drafts: [String] = []
            let writing = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
                let anna = await mail.addAccount("anna@example.org")
                for _ in 0..<2 { drafts.append(await mail.add(anna, .drafts, thread: "t")) }
            }
            defer { writing.close() }
            let draft = ThreadModel(app: writing.app, message: drafts[1])
            await draft.open()
            await draft.settled()
            #expect(MailActions(selection: draft.selection).replyTarget == nil && draft.perform(.reply) == .done)
        }
        try await step("the screens keep their rows and send their actions while the resume is held, and making the root view again asks the engine nothing") {
            var ids: [String] = []
            let mail = FakeMailEngine()
            let anna = await mail.addAccount("anna@example.org")
            for _ in 0..<2 { ids.append(await mail.add(anna, thread: "t")) }
            let engine = ScriptedEngine(mail.script)
            await engine.setSettingsScript { request in await mail.settingsAnswer(request) }
            let gate = TestGate()
            defer { gate.open() }
            let host = FakeEngineHost(engine: engine, resuming: { await gate.wait() })
            let app = AppModel(client: AppModel.engineClient(engine), host: host)
            app.capabilities = .mac
            app.setBadge = { _ in }
            await app.startEngine()
            let inbox = InboxModel(app: app, scope: .allAccounts, defaults: freshDefaults())
            await inbox.settled()
            let drawer = DrawerModel(app: app, selected: nil)
            let thread = ThreadModel(app: app, message: ids[1])
            await thread.open()
            await thread.settled()
            let rows = inbox.sections.flatMap(\.rows).count
            #expect(rows > 0)
            await app.sceneChanged(toActive: false, grace: .milliseconds(10)).value
            app.sceneChanged(toActive: true)
            try await waitUntilAsync("the resume held") { gate.arrived == 1 }
            #expect(inbox.sections.flatMap(\.rows).count == rows && !drawer.sections.isEmpty && !app.engineFolders.isEmpty)
            #expect(thread.perform(.flag) == .done)
            try await waitUntilAsync("the action sent and held by the engine") { await engine.heldCommands > 0 }
            #expect(!inbox.failed)
            gate.open()

            let world = try await MailWorld.make { mail in
                let account = await mail.addAccount("anna@example.org")
                await mail.add(account)
            }
            defer { world.close() }
            func settled(_ screens: RootScreens) async {
                await screens.inbox.settled()
                await screens.calendar.settled()
                await screens.contacts.settled()
            }
            let before = await world.engine.commands.count
            _ = RootView(app: world.app)
            await settled(world.app.screens { RootScreens(app: world.app) })
            let asked = await world.engine.commands.count
            let making = asked - before
            try #require(making > 0, "the screens' first making reads")
            _ = RootView(app: world.app)
            _ = RootView(app: world.app)
            await settled(RootScreens(app: world.app))
            #expect(await world.engine.commands.count == asked + making)
        }
    }
}

/// A module's line in Settings: whether the app was there for it as it was drawn; nil until it was.
@MainActor private final class ReachingBanner: SettingsBanner {
    var reached: Bool?

    func banner() -> AnyView { AnyView(Reaching(banner: self)) }

    private struct Reaching: View {
        let banner: ReachingBanner
        @Environment(AppModel.self) private var app: AppModel?

        var body: some View {
            Color.clear.frame(height: 1).onAppear { banner.reached = app != nil }
        }
    }
}
