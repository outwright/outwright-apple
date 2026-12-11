// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The mail list on the engine: what it lists, how its broadcasts keep it current, and what its
/// actions ask of the engine.
@MainActor @Suite struct InboxModelTests {
    private func ids(_ model: InboxModel) -> Set<String> {
        Set(model.sections.flatMap(\.rows).map(\.id))
    }

    private func defaults(focused: Bool = true) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "inbox-\(UUID().uuidString)"))
        defaults.set(focused, forKey: SettingsKeys.focusedInbox)
        return defaults
    }

    private func inbox(
        _ world: MailWorld, _ scope: MailScope = .allAccounts, defaults: UserDefaults? = nil
    ) async throws -> InboxModel {
        let model = InboxModel(app: world.app, scope: scope, defaults: try defaults ?? self.defaults())
        await model.settled()
        return model
    }

    @Test func testInboxListsFromEngine() async throws {
        var anna = ""
        var mail: [String] = []
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            mail.append(await engine.add(anna, subject: "One"))
            mail.append(await engine.add(anna, subject: "Two"))
            await engine.add(anna, .sent, subject: "Sent")
        }
        let model = try await inbox(world)
        #expect(model.sections.flatMap(\.rows).map(\.id) == mail.reversed())
        let asked = try #require(await world.commands("mail.list").first)
        #expect(asked.params["folder"] == nil, "every account's Inbox")
        #expect(asked.params["focus"] == "focused")
    }

    /// The list made at launch, before the engine answers, lists once the engine has started: the
    /// failure of that first look is not left showing.
    @Test func aListMadeBeforeTheEngineStartedListsOnceItHas() async throws {
        var mail: [String] = []
        let settings = try defaults()
        var early: InboxModel?
        let world = try await MailWorld.make(prepare: { app in
            early = InboxModel(app: app, scope: .allAccounts, defaults: settings)
        }) { engine in
            let anna = await engine.addAccount("anna@example.org")
            mail.append(await engine.add(anna, subject: "One"))
        }
        let model = try #require(early)
        try await world.until { await MainActor.run { !model.failed && !model.sections.isEmpty } }
        await model.settled()
        #expect(!model.failed)
        #expect(model.sections.flatMap(\.rows).map(\.id) == mail)
    }

    /// An account's first sync fills a folder the list looked at empty, and the engine tells no
    /// mail change for it (mail there before the first look is not announced): the sync ending
    /// lists again, so an upgraded phone shows its mail without a restart.
    @Test func aListShownEmptyListsWhenTheFirstSyncEnds() async throws {
        var anna = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            let id = anna
            await engine.changeAccounts { $0.change(id) { $0.state = nil } }
        }
        let model = try await inbox(world)
        #expect(model.sections.isEmpty)
        let mail = await world.mail.add(anna, subject: "One")
        await world.engine.broadcast("sync", .object(["account": .string(anna), "state": .string("synced"), "pending": .number(0)]))
        try await world.until { await MainActor.run { !model.sections.isEmpty } }
        #expect(model.sections.flatMap(\.rows).map(\.id) == [mail])
    }

    /// At launch, before the engine has answered, the Inbox is waiting for its mail: no failure
    /// shows and it is not empty; once the engine answers, the rows come.
    @Test func aListBeforeTheEngineAnswersWaitsForItsMail() async throws {
        let world = try await MailWorld.make(starts: false, prepare: { _ in }) { engine in
            let anna = await engine.addAccount("anna@example.org")
            await engine.add(anna, subject: "One")
        }
        let model = try await inbox(world)
        #expect(!model.failed)
        #expect(model.waitsForMail)
        await world.app.startEngine()
        try await world.until { await MainActor.run { !model.sections.isEmpty } }
        #expect(!model.waitsForMail)
        #expect(!model.failed)
    }

    /// Once the engine has answered and every account has synced, an empty Inbox is empty, not
    /// waiting.
    @Test func anEmptyInboxAfterTheEngineAnsweredIsNotWaiting() async throws {
        let world = try await MailWorld.make { engine in
            await engine.addAccount("anna@example.org")
        }
        let model = try await inbox(world)
        #expect(model.sections.isEmpty)
        #expect(!model.waitsForMail)
    }

    /// The sync an open of the folder on screen started shows on the list; the engine's other
    /// syncs of it, a sync of another folder, and a pull (whose own spinner shows) do not.
    @Test func theSyncAnOpenStartedShowsOnTheList() async throws {
        var anna = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            await engine.add(anna, .sent, subject: "Sent")
        }
        let sent = await world.mail.folder(anna, .sent)
        let inboxFolder = await world.mail.folder(anna, .inbox)
        let model = try await inbox(world, .folder(sent))
        let tell = { (work: [JSONValue]) in
            await world.engine.broadcast("activity", .object(["account": .string(anna), "work": .array(work)]))
        }
        let sync = { (folder: String, opened: Bool) -> JSONValue in
            .object(["kind": .string("sync"), "folder": .string(folder), "opened": .bool(opened)])
        }
        #expect(!model.syncsOnOpen)
        await tell([sync(sent, false), sync(inboxFolder, true)])
        try await world.until { await MainActor.run { world.app.engineActivity[anna] != nil } }
        #expect(!model.syncsOnOpen)
        await tell([sync(sent, true)])
        try await world.until { await MainActor.run { model.syncsOnOpen } }
        #expect(model.syncsOnOpen)
        model.scope = MailScope.folder(inboxFolder)
        #expect(!model.syncsOnOpen)
        model.scope = MailScope.folder(sent)
        await tell([])
        try await world.until { await MainActor.run { !model.syncsOnOpen } }
        #expect(!model.syncsOnOpen)
    }

    /// While a pull is on, its own spinner shows: the sync an open started shows only once it ends.
    @Test func aPullsSpinnerStandsForTheSyncAnOpenStarted() async throws {
        var anna = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
        }
        let sent = await world.mail.folder(anna, .sent)
        let (pulled, release) = AsyncStream<Void>.makeStream()
        let model = InboxModel(
            app: world.app, scope: .folder(sent), refresher: { for await _ in pulled { return } },
            defaults: try defaults())
        await model.settled()
        let pull = Task { await model.refresh() }
        try await world.until { await MainActor.run { model.isRefreshing } }
        await world.engine.broadcast("activity", .object([
            "account": .string(anna),
            "work": .array([.object(["kind": .string("sync"), "folder": .string(sent), "opened": .bool(true)])])
        ]))
        try await world.until { await MainActor.run { world.app.engineActivity[anna] != nil } }
        #expect(!model.syncsOnOpen)
        release.yield()
        await pull.value
        #expect(model.syncsOnOpen)
    }

    @Test func testBroadcastRefetchesNamedRowsOnly() async throws {
        var anna = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            for index in 0..<(InboxModel.page + 20) {
                await engine.add(anna, subject: "Mail \(index)")
            }
        }
        let model = try await inbox(world)
        await model.loadMore()
        #expect(ids(model).count == InboxModel.page + 20, "paged to its second page")
        let listsBefore = await world.commands("mail.list").count
        let newest = try #require(model.sections.first?.rows.first)
        await world.mail.setUnread(newest.id, false)
        await world.broadcast(
            MailBroadcast(account: anna, folder: await world.mail.folder(anna, .inbox), changed: [newest.id],
                threads: [newest.thread]))
        try await waitUntil { model.sections.first?.rows.first?.unread == false }
        await model.settled()
        let lists = await world.commands("mail.list").dropFirst(listsBefore)
        #expect(lists.map { $0.params["threads"] } == [newest.thread], "only the row named, not page one")
        #expect(ids(model).count == InboxModel.page + 20, "the owner's place in the list stays")
        #expect(model.sections.first?.rows.first?.unread == false)
    }

    /// Many messages changed at once (Mark all read on a large Inbox) are listed again in a few
    /// reads of their threads, not one read per message.
    @Test func manyChangedMessagesAreListedAgainTogether() async throws {
        var anna = ""
        var mail: [String] = []
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            for index in 0..<40 { mail.append(await engine.add(anna, subject: "Mail \(index)")) }
        }
        let model = try await inbox(world)
        let listsBefore = await world.commands("mail.list").count
        let inbox = await world.mail.folder(anna, .inbox)
        var changes: [MailBroadcast] = []
        for id in mail {
            await world.mail.setUnread(id, false)
            let thread = try #require(model.sections.flatMap(\.rows).first { $0.id == id }?.thread)
            changes.append(MailBroadcast(account: anna, folder: inbox, changed: [id], threads: [thread]))
        }
        // The broadcasts of one turn, as the daemon sends them for Mark all read: delivered with no
        // wait between them, so how fast the machine is cannot change how many join one read.
        for change in changes { model.mailChanged(change) }
        try await waitUntil { model.sections.flatMap(\.rows).allSatisfy { !$0.unread } }
        await model.settled()
        #expect(model.sections.flatMap(\.rows).allSatisfy { !$0.unread })
        let lists = await world.commands("mail.list").count - listsBefore
        #expect(lists == 1, "\(lists) reads for 40 changed messages")
    }

    @Test func testBroadcastForOtherFolderIgnored() async throws {
        var anna = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            await engine.add(anna, subject: "In the Inbox")
        }
        let model = try await inbox(world)
        let listsBefore = await world.commands("mail.list").count
        let sent = await world.mail.folder(anna, .sent)
        let added = await world.mail.add(anna, .sent, subject: "Sent")
        await world.broadcast(MailBroadcast(account: anna, folder: sent, added: [added], threads: ["t99"]))
        // A broadcast the list takes is handled before one sent after it: wait for that one.
        let inbox = await world.mail.folder(anna, .inbox)
        await world.broadcast(MailBroadcast(account: anna, folder: inbox, changed: [], threads: ["t-none"]))
        try await world.until { await world.commands("mail.list").contains { $0.params["threads"] == "t-none" } }
        await model.settled()
        let lists = await world.commands("mail.list").dropFirst(listsBefore)
        #expect(lists.map { $0.params["threads"] } == ["t-none"], "nothing asked for the Sent folder")
    }

    @Test func testFocusedOtherSplit() async throws {
        var anna = ""
        var focused = ""
        var other = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            focused = await engine.add(anna, focus: .focused)
            other = await engine.add(anna, focus: .other)
        }
        let model = try await inbox(world)
        #expect(ids(model) == [focused])
        model.inboxClass = .other
        await model.settled()
        #expect(ids(model) == [other])
        #expect(await world.commands("mail.list").last?.params["focus"] == "other")
    }

    @Test func focusedInboxOffShowsEverything() async throws {
        var focused = ""
        var other = ""
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            focused = await engine.add(anna, focus: .focused)
            other = await engine.add(anna, focus: .other)
        }
        let model = try await inbox(world, defaults: try defaults(focused: false))
        #expect(!model.showsFocusedOther)
        #expect(ids(model) == [focused, other])
        model.isFocusedInboxOn = true
        await model.settled()
        #expect(model.showsFocusedOther)
        #expect(ids(model) == [focused])
    }

    @Test func otherFoldersIgnoreFocusedAndOther() async throws {
        var anna = ""
        var sent = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            sent = await engine.add(anna, .sent, focus: .other)
        }
        let model = try await inbox(world, .folder(await world.mail.folder(anna, .sent)))
        #expect(!model.showsFocusedOther)
        #expect(ids(model) == [sent])
        #expect(await world.commands("mail.list").last?.params["focus"] == "all")
    }

    @Test func allAccountsShowsEveryInbox() async throws {
        var anna = ""
        var first = ""
        var second = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            let bo = await engine.addAccount("bo@example.org")
            first = await engine.add(anna)
            second = await engine.add(bo)
            await engine.add(bo, .sent)
        }
        let model = try await inbox(world)
        #expect(ids(model) == [first, second])
        model.scope = .folder(await world.mail.folder(anna, .inbox))
        await model.settled()
        #expect(ids(model) == [first])
    }

    @Test func swipeSettingDrivesTheRowAction() async throws {
        let world = try await MailWorld.make()
        let defaults = try defaults()
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: defaults)
        #expect(model.swipeAction(.leading) == .flag)
        #expect(model.swipeAction(.trailing) == .delete)
        defaults.set(SwipeAction.archive.rawValue, forKey: SettingsKeys.swipeLeading)
        defaults.set(SwipeAction.none.rawValue, forKey: SettingsKeys.swipeTrailing)
        #expect(model.swipeAction(.leading) == .archive)
        #expect(model.swipeAction(.trailing) == SwipeAction.none)
        defaults.set("nonsense", forKey: SettingsKeys.swipeLeading)
        #expect(model.swipeAction(.leading) == .flag)
    }

    /// The Junk swipe reports junk; in Junk the same swipe is Not junk.
    @Test func theJunkSwipeReportsJunkAndInJunkNotJunk() async throws {
        var anna = ""
        var inInbox = ""
        var inJunk = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            inInbox = await engine.add(anna, thread: "i")
            inJunk = await engine.add(anna, .junk, thread: "j")
        }
        let defaults = try defaults()
        defaults.set(SwipeAction.junk.rawValue, forKey: SettingsKeys.swipeTrailing)
        let model = try await inbox(world, defaults: defaults)
        model.swipe(.trailing, on: inInbox)
        await model.settled()
        await model.pending.commit()
        #expect(await world.commands("mail.report").map(\.params) == [["ids": inInbox]])
        let junk = try await inbox(world, .folder(await world.mail.folder(anna, .junk)), defaults: defaults)
        junk.swipe(.trailing, on: inJunk)
        await junk.settled()
        await junk.pending.commit()
        #expect(await world.commands("mail.report").last?.params == ["ids": inJunk, "notJunk": "yes"])
        #expect(await world.mail.message(inJunk)?.folder == world.mail.folder(anna, .inbox))
    }

    @Test func swipeLeftDeletesThroughTheUndoWindow() async throws {
        var anna = ""
        var id = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            id = await engine.add(anna)
        }
        let model = try await inbox(world)
        model.swipe(.trailing, on: id)
        await model.settled()
        #expect(ids(model).isEmpty)
        #expect(await world.commands("mail.delete").isEmpty, "nothing reaches the engine in the window")
        await model.pending.commit()
        #expect(await world.commands("mail.delete").map { $0.params["ids"] } == [id])
        #expect(await world.mail.message(id)?.folder == world.mail.folder(anna, .trash))
    }

    @Test func testThreadOpens() async throws {
        var anna = ""
        var older = ""
        var newer = ""
        var sent = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            older = await engine.add(anna, thread: "t")
            newer = await engine.add(anna, thread: "t")
            sent = await engine.add(anna, .sent, thread: "t")
        }
        let model = try await inbox(world)
        #expect(ids(model) == [newer])
        #expect(model.sections.first?.rows.first?.threadCount == 2)
        model.swipe(.trailing, on: newer)
        await model.settled()
        let asked = try #require(await world.commands("mail.thread").last)
        #expect(asked.params == ["thread": "t", "folder": await world.mail.folder(anna, .inbox)])
        #expect(model.pending.hidden == [older, newer], "the conversation in its folder, not its Sent mail")
        await model.pending.commit()
        let trash = await world.mail.folder(anna, .trash)
        #expect(await world.mail.message(older)?.folder == trash)
        #expect(await world.mail.message(newer)?.folder == trash)
        #expect(await world.mail.message(sent)?.folder == world.mail.folder(anna, .sent))
    }

    @Test func swipeRightTogglesFlagAtOnce() async throws {
        var id = ""
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            id = await engine.add(anna)
        }
        let model = try await inbox(world)
        model.swipe(.leading, on: id)
        await model.settled()
        #expect(model.sections.flatMap(\.rows).first?.flagged == true)
        model.swipe(.leading, on: id)
        await model.settled()
        #expect(model.sections.flatMap(\.rows).first?.flagged == false)
        #expect(await world.commands("mail.mark").map { $0.params["flagged"] } == ["yes", "no"])
    }

    @Test func deleteInTrashIsNotStaged() async throws {
        var anna = ""
        var id = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            id = await engine.add(anna, .trash)
        }
        let inInbox = try await inbox(world, .folder(await world.mail.folder(anna, .inbox)))
        #expect(!inInbox.needsConfirmation(for: .delete))
        let model = try await inbox(world, .folder(await world.mail.folder(anna, .trash)))
        #expect(model.needsConfirmation(for: .delete))
        #expect(!model.needsConfirmation(for: .archive))
        model.deleteForGood([id])
        await model.settled()
        #expect(model.pending.current == nil)
        #expect(await world.mail.message(id) == nil)
        #expect(ids(model).isEmpty)
    }

    @Test func markAllReadMarksTheFolder() async throws {
        var anna = ""
        var archived = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            await engine.add(anna, thread: "t")
            await engine.add(anna, thread: "t")
            await engine.add(anna, focus: .other)
            archived = await engine.add(anna, .archive)
        }
        let inboxID = await world.mail.folder(anna, .inbox)
        let model = try await inbox(world, .folder(inboxID))
        model.markAllRead()
        await model.settled()
        #expect(await world.commands("mail.mark_all_read").map { $0.params["folder"] } == [inboxID])
        #expect(await world.mail.message(archived)?.unread == true)
        #expect(model.sections.flatMap(\.rows).allSatisfy { !$0.unread })
    }

    @Test func aFailedChangeSaysSo() async throws {
        var id = ""
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            id = await engine.add(anna)
        }
        let model = try await inbox(world)
        await world.mail.fail("mail.mark")
        model.swipe(.leading, on: id)
        await model.settled()
        #expect(model.failed)
    }

    @Test func refreshRunsTheRefresherAndReloads() async throws {
        var anna = ""
        let world = try await MailWorld.make { engine in anna = await engine.addAccount("anna@example.org") }
        let mail = world.mail
        let model = InboxModel(
            app: world.app, scope: .allAccounts, refresher: { await mail.add(anna, subject: "New") },
            defaults: try defaults())
        await model.settled()
        #expect(ids(model).isEmpty)
        await model.refresh()
        #expect(ids(model).count == 1)
    }

    // MARK: - Kept lists, cancel, paging

    /// Review Focus 5: Focused → Other → Focused while the engine takes a while to list (2 s, so a
    /// machine slowed by other work still switches back before Other's answer). Focused's kept rows
    /// show at once, the Other call is cancelled in the engine, no Other row lands in Focused, and one
    /// load of Focused runs at the end.
    @Test func testQuickSwitchShowsKeptRowsAndCancels() async throws {
        var focused: [String] = []
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            for _ in 0..<3 { focused.append(await engine.add(anna, focus: .focused)) }
            for _ in 0..<3 { await engine.add(anna, focus: .other) }
        }
        let model = try await inbox(world)
        #expect(ids(model) == Set(focused))
        // Other's read waits until the test lets it answer; the cancel is awaited as it comes.
        await world.mail.hold("mail.list") { $0.params["focus"] == "other" }
        let (cancels, cancelled) = AsyncStream<Void>.makeStream()
        await world.engine.setCancelHandler { _ in cancelled.yield() }
        let before = await world.commands("mail.list").count
        model.inboxClass = .other
        try await world.mail.whenHeld("mail.list")
        model.inboxClass = .focused
        #expect(ids(model) == Set(focused), "Focused's kept rows, at once")
        var cancel = cancels.makeAsyncIterator()
        _ = await cancel.next()
        #expect(await world.engine.cancelledCommands.map { $0.params["focus"] } == ["other"])
        await world.mail.release("mail.list")
        await model.settled()
        #expect(ids(model) == Set(focused), "no Other row in Focused")
        let after = await world.commands("mail.list").dropFirst(before)
        #expect(after.filter { $0.params["focus"] == "focused" }.count == 1, "one load at the end")
    }

    /// Scrolling reads the page after the last row by the engine's cursor, never the list again from
    /// the top.
    @Test func testScrollReadsNextPageByCursor() async throws {
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            for _ in 0..<(InboxModel.page + 50) { await engine.add(anna) }
        }
        let model = try await inbox(world)
        let before = await world.commands("mail.list").count
        await model.loadMore()
        #expect(ids(model).count == InboxModel.page + 50)
        let reads = await world.commands("mail.list").dropFirst(before)
        #expect(reads.count == 1)
        #expect(reads.first?.cursor != nil, "the next page, by its cursor")
    }

    /// The broadcasts of one turn about the same threads are one read, each thread named once.
    @Test func testBroadcastRefetchIsCoalesced() async throws {
        var anna = ""
        var mail: [String] = []
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            mail.append(await engine.add(anna, thread: "t-a"))
            mail.append(await engine.add(anna, thread: "t-b"))
        }
        let model = try await inbox(world)
        let before = await world.commands("mail.list").count
        let inbox = await world.mail.folder(anna, .inbox)
        for _ in 0..<5 {
            model.mailChanged(MailBroadcast(account: anna, folder: inbox, changed: [mail[0]], threads: ["t-a"]))
            model.mailChanged(MailBroadcast(account: anna, folder: inbox, changed: [mail[1]], threads: ["t-b"]))
        }
        await model.settled()
        let reads = await world.commands("mail.list").dropFirst(before)
        #expect(reads.count == 1)
        let named = (reads.first?.params["threads"] ?? "").split(separator: ",").map(String.init)
        #expect(named.sorted() == ["t-a", "t-b"])
    }

    /// A refetch read for one list and answered after a switch to another puts nothing of the first
    /// into the second.
    @Test func aRefetchAnsweredAfterASwitchPutsNothingInTheOtherList() async throws {
        var anna = ""
        var focused = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            focused = await engine.add(anna, focus: .focused)
            await engine.add(anna, focus: .other)
        }
        let model = try await inbox(world)
        await world.mail.hold("mail.list") { $0.params["threads"] != nil }
        let merging = Task { await model.merge(threads: ["t" + focused.dropFirst()]) }
        try await world.mail.whenHeld("mail.list")
        model.inboxClass = .other
        await world.mail.release("mail.list")
        await merging.value
        await model.settled()
        #expect(!ids(model).contains(focused))
        #expect(model.sections.flatMap(\.rows).allSatisfy { $0.focus == .other })
    }

    /// A switch is never queued behind the list's changes and their refetches: its read goes first.
    @Test func testSwitchRunsAheadOfRefetches() async throws {
        var anna = ""
        var mail = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            mail = await engine.add(anna, thread: "t-a", focus: .focused)
            await engine.add(anna, focus: .other)
        }
        let model = try await inbox(world)
        await world.mail.hold("mail.mark")
        model.swipe(.leading, on: mail)
        try await world.mail.whenHeld("mail.mark")
        model.mailChanged(
            MailBroadcast(account: anna, folder: await world.mail.folder(anna, .inbox), changed: [mail], threads: ["t-a"]))
        model.inboxClass = .other
        try await world.until { await world.commands("mail.list").contains { $0.params["focus"] == "other" } }
        let marks = await world.commands("mail.mark")
        let commands = await world.engine.commands.map(\.command)
        #expect(!marks.isEmpty, "the change was asked of the engine")
        let other = try #require(await world.engine.commands.lastIndex { $0.params["focus"] == "other" })
        let refetch = await world.engine.commands.firstIndex { $0.params["threads"] != nil }
        #expect(refetch.map { other < $0 } ?? true, "the switch's read before the refetch: \(commands)")
        await world.mail.release("mail.mark")
        await model.settled()
        #expect(model.sections.flatMap(\.rows).allSatisfy { $0.focus == .other })
    }

    /// Broadcasts lost (the stream overflowed) leave every kept list out of step: the list in view is
    /// read again from its first page, and what changed meanwhile shows.
    @Test func testOverflowMarksListsStale() async throws {
        var gone = ""
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            gone = await engine.add(anna)
            for _ in 0..<(InboxModel.page + 20) { await engine.add(anna) }
        }
        let model = try await inbox(world)
        await model.loadMore()
        #expect(ids(model).contains(gone))
        // Gone from the engine with its broadcast lost.
        await world.mail.remove(gone)
        let before = await world.commands("mail.list").count
        world.app.engineBroadcast(.overflowed)
        try await world.until { await world.commands("mail.list").count > before }
        await model.settled()
        #expect(!ids(model).contains(gone))
        let reads = await world.commands("mail.list").dropFirst(before)
        #expect(reads.first.map { $0.cursor == nil && $0.params["threads"] == nil } == true, "from the top")
    }

    /// A list shown again shows what it kept at once, then is brought in step.
    @Test func aListShownAgainShowsWhatItKeptAtOnce() async throws {
        var anna = ""
        var inInbox = ""
        let world = try await MailWorld.make { engine in
            anna = await engine.addAccount("anna@example.org")
            inInbox = await engine.add(anna)
            await engine.add(anna, .sent)
        }
        let model = try await inbox(world)
        model.scope = .folder(await world.mail.folder(anna, .sent))
        await model.settled()
        let newer = await world.mail.add(anna)
        model.scope = .allAccounts
        #expect(ids(model) == [inInbox], "kept, before any answer")
        await model.settled()
        #expect(ids(model) == [inInbox, newer], "then in step")
    }

    /// At most eight lists are kept: the one shown longest ago goes first.
    @Test func theCacheKeepsEightListsAtMost() {
        let cache = ListCache()
        let keys = (0..<9).map { ListKey(scope: .folder("f\($0)"), focus: .all, filter: .all) }
        let empty = ListCache.Kept(rows: [], next: nil)
        for key in keys { cache.keep(empty, for: key) }
        #expect(cache.kept(for: keys[0]) == nil)
        #expect(cache.kept(for: keys[8])?.rows == [])
        _ = cache.kept(for: keys[1])
        cache.keep(empty, for: ListKey(scope: .allAccounts, focus: .all, filter: .all))
        #expect(cache.kept(for: keys[1]) != nil, "shown lately, so kept")
        #expect(cache.kept(for: keys[2]) == nil)
    }

    /// Midnight, or another time zone: the rows' labels and the days' titles are worked out again at
    /// once, not when the list next changes, and not as the list is drawn.
    @Test func aClockChangeLabelsTheListAgain() async throws {
        var mail = ""
        let world = try await MailWorld.make { engine in
            let anna = await engine.addAccount("anna@example.org")
            mail = await engine.add(anna, subject: "One", date: Date(timeIntervalSince1970: 1_800_000_000))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let sent = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = ManualClock(sent.addingTimeInterval(60))
        let model = InboxModel(
            app: world.app, scope: .allAccounts, calendar: calendar, now: { clock.now }, defaults: try defaults())
        await model.settled()
        #expect(model.sections.first?.labels[mail] == DaySections.rowLabel(sent, now: clock.now, calendar: calendar))
        clock.now = sent.addingTimeInterval(86_400)
        world.app.clockChanges &+= 1
        try await waitUntil { model.sections.first?.title == "Yesterday" }
        #expect(model.sections.first?.title == "Yesterday")
        #expect(model.sections.first?.labels[mail] == "Yesterday")
    }
}

/// A clock a test moves.
private final class ManualClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}
