// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The Mac mail window's layout: conversations opened in the list, the sidebar's sections folded
/// and the one in view always open, and the Today pane's agenda beside the mail.
@MainActor @Suite struct MacWindowLayoutTests {
    // MARK: Conversations in the list

    private struct Thread {
        let world: MailWorld
        let inbox: InboxModel
        let selection: MacMailSelection
        let conversations: MacConversations
        /// The thread's messages, oldest first.
        let messages: [String]
        let alone: String
    }

    private func thread() async throws -> Thread {
        var messages: [String] = []
        var alone = ""
        var folder = ""
        let world = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
            let anna = await mail.addAccount("anna@example.org")
            alone = await mail.add(anna, subject: "Alone")
            for _ in 0..<3 { messages.append(await mail.add(anna, subject: "Plans", thread: "t-plans")) }
            folder = await mail.folder(anna, .inbox)
        }
        let defaults = try #require(UserDefaults(suiteName: "mac-layout-\(UUID().uuidString)"))
        let inbox = InboxModel(app: world.app, scope: .folder(folder), defaults: defaults)
        await inbox.settled()
        let selection = MacMailSelection()
        selection.rowsChanged(inbox.sections.flatMap(\.rows))
        return Thread(
            world: world, inbox: inbox, selection: selection,
            conversations: MacConversations(app: world.app, selection: selection), messages: messages, alone: alone)
    }

    private func row(_ setup: Thread, thread: String) throws -> MailRow {
        try #require(setup.inbox.sections.flatMap(\.rows).first { $0.thread == thread })
    }

    @Test func aConversationOpensInTheListWithItsMessagesNewestFirst() async throws {
        let setup = try await thread()
        let plans = try row(setup, thread: "t-plans")
        #expect(!setup.conversations.isExpanded(plans))
        await setup.conversations.toggle(plans)
        #expect(setup.conversations.isExpanded(plans))
        #expect(setup.conversations.messages(of: plans).map(\.id) == setup.messages.reversed())
        await setup.conversations.toggle(plans)
        #expect(!setup.conversations.isExpanded(plans))
        #expect(setup.conversations.messages(of: plans).isEmpty)
    }

    @Test func testFailedThreadShowsTheProblem() async throws {
        let setup = try await thread()
        let plans = try row(setup, thread: "t-plans")
        await setup.world.mail.fail("mail.thread")
        await setup.conversations.toggle(plans)
        #expect(setup.conversations.readFailed(plans))
        // Read again once it reads: the problem goes.
        await setup.world.mail.succeed("mail.thread")
        await setup.conversations.toggle(plans)
        await setup.conversations.toggle(plans)
        #expect(!setup.conversations.readFailed(plans))
        #expect(setup.conversations.messages(of: plans).map(\.id) == setup.messages.reversed())
    }

    @Test func aConversationListsItsDeletedMessagesOnlyWhenListedInDeleted() async throws {
        var (kept, trashed, inbox, trash) = ("", "", "", "")
        let world = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
            let anna = await mail.addAccount("anna@example.org")
            kept = await mail.add(anna, subject: "Plans", thread: "t-plans")
            trashed = await mail.add(anna, .trash, subject: "Plans", thread: "t-plans")
            (inbox, trash) = (await mail.folder(anna, .inbox), await mail.folder(anna, .trash))
        }
        let defaults = try #require(UserDefaults(suiteName: "mac-layout-\(UUID().uuidString)"))
        for (folder, shown) in [(inbox, [kept]), (trash, [trashed, kept])] {
            let list = InboxModel(app: world.app, scope: .folder(folder), defaults: defaults)
            await list.settled()
            let selection = MacMailSelection()
            let conversations = MacConversations(app: world.app, selection: selection)
            let plans = try #require(list.sections.flatMap(\.rows).first { $0.thread == "t-plans" })
            await conversations.toggle(plans)
            #expect(conversations.messages(of: plans).map(\.id) == shown)
        }
    }

    @Test func choosingAMessageOpensItsConversationAtThatMessage() async throws {
        let setup = try await thread()
        let plans = try row(setup, thread: "t-plans")
        await setup.conversations.toggle(plans)
        let oldest = try #require(setup.messages.first)
        setup.conversations.choose(oldest, in: plans)
        #expect(setup.selection.rows == [plans.id])
        #expect(setup.selection.message == oldest)
        // The same message chosen again, after scrolling away: the pane goes back to it.
        let first = setup.selection.choice
        setup.conversations.choose(oldest, in: plans)
        #expect(setup.selection.choice != first)
        #expect(setup.selection.message == oldest)
        // Another row chosen in the list: no message of the old conversation is followed.
        setup.selection.rows = [setup.alone]
        #expect(setup.selection.message == nil)
    }

    @Test func theReadingPaneGoesToTheMessageChosen() async throws {
        let setup = try await thread()
        let plans = try row(setup, thread: "t-plans")
        let model = ThreadModel(app: setup.world.app, message: plans.id)
        await model.open()
        let oldest = try #require(setup.messages.first)
        #expect(model.items.first { $0.id == oldest }?.isExpanded == false)
        await model.show(oldest)
        let shown = try #require(model.items.first { $0.id == oldest })
        #expect(shown.isExpanded)
        #expect(shown.content != nil)
        #expect(model.shownMessage == oldest)
        let showings = model.showings
        await model.show(oldest)
        #expect(model.showings != showings)
    }

    @Test func anOpenConversationTakesInAReplyAndIsNotReadAgainOtherwise() async throws {
        let setup = try await thread()
        let plans = try row(setup, thread: "t-plans")
        await setup.conversations.toggle(plans)
        // The list changed elsewhere: the open conversation is not read again.
        setup.conversations.rowsChanged(setup.inbox.sections.flatMap(\.rows))
        #expect(!setup.conversations.isReading)
        // A reply came in: its row is the conversation's newest message, read in under it.
        let anna = try #require(setup.world.app.engineAccounts.first?.id)
        let reply = await setup.world.mail.add(anna, subject: "Plans", thread: "t-plans")
        var newer = plans
        newer.id = reply
        newer.threadCount += 1
        setup.conversations.rowsChanged([newer])
        await setup.conversations.settled()
        #expect(setup.conversations.messages(of: newer).first?.id == reply)
    }

    @Test func aConversationThatLeavesTheListCloses() async throws {
        let setup = try await thread()
        let plans = try row(setup, thread: "t-plans")
        await setup.conversations.toggle(plans)
        setup.conversations.rowsChanged(setup.inbox.sections.flatMap(\.rows).filter { $0.thread != "t-plans" })
        #expect(!setup.conversations.isExpanded(plans))
    }

    @Test func anOpenConversationIsReadAgainWhenItsRowChanges() async throws {
        let setup = try await thread()
        let plans = try row(setup, thread: "t-plans")
        await setup.conversations.toggle(plans)
        // Read in the pane, or flagged elsewhere: its messages' looks follow.
        var read = plans
        read.unread.toggle()
        setup.conversations.rowsChanged([read])
        #expect(setup.conversations.isReading)
        await setup.conversations.settled()
        #expect(setup.conversations.isExpanded(read))
    }

    @Test func aConversationDownToOneMessageCloses() async throws {
        let setup = try await thread()
        let plans = try row(setup, thread: "t-plans")
        await setup.conversations.toggle(plans)
        var alone = plans
        alone.threadCount = 1
        setup.conversations.rowsChanged([alone])
        #expect(!setup.conversations.isExpanded(alone))
    }

    @Test func aConversationClosedOrGoneWhileItIsReadStaysClosed() async throws {
        let setup = try await thread()
        let plans = try row(setup, thread: "t-plans")
        let conversations = setup.conversations
        let engine = setup.world.engine
        // The conversation's read held, so each change comes while it is read.
        defer { engine.release("mail.thread") }
        // Closed again before its messages came.
        engine.hold("mail.thread")
        let opening = Task { await conversations.toggle(plans) }
        try await engine.whenHeld("mail.thread")
        await conversations.toggle(plans)
        engine.release("mail.thread")
        await opening.value
        await conversations.settled()
        #expect(!conversations.isExpanded(plans))
        // Its row left the list (archived) before its messages came.
        engine.hold("mail.thread")
        let again = Task { await conversations.toggle(plans) }
        try await engine.whenHeld("mail.thread")
        conversations.rowsChanged([])
        engine.release("mail.thread")
        await again.value
        conversations.rowsChanged([plans])
        #expect(!conversations.isExpanded(plans))
    }

    // MARK: The sidebar's sections

    @Test func foldedSectionsAreKeptAndTheOneInViewOpens() throws {
        var sections = MacSidebarSections(stored: "")
        #expect(sections.isExpanded("acct-1"))
        sections.setExpanded("acct-1", false)
        sections.setExpanded(MacSidebarSections.favorites, false)
        // Kept across launches.
        let again = MacSidebarSections(stored: sections.stored)
        #expect(!again.isExpanded("acct-1"))
        #expect(!again.isExpanded(MacSidebarSections.favorites))
        #expect(again.isExpanded("acct-2"))
        sections.setExpanded("acct-1", true)
        #expect(sections.isExpanded("acct-1"))
        // A folder of a folded section comes into view: that section opens, and only it.
        let opened = try #require(MacSidebarSections.showing("acct-1", stored: again.stored))
        #expect(MacSidebarSections(stored: opened).isExpanded("acct-1"))
        #expect(!MacSidebarSections(stored: opened).isExpanded(MacSidebarSections.favorites))
        // Already open: nothing is written.
        #expect(MacSidebarSections.showing("acct-2", stored: again.stored) == nil)
        #expect(MacSidebarSections.showing(nil, stored: again.stored) == nil)
    }

    @Test func theSectionOfTheFolderInViewIsTheOneToOpen() async throws {
        var anna = ""
        var receipts = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            receipts = await mail.addFolder(anna, "Receipts")
        }
        let app = world.app
        app.capabilities = .mac
        let navigation = MacNavigation(app: app, drawer: DrawerModel(app: app, selected: nil))
        navigation.select(folder: receipts)
        #expect(navigation.sectionInView == anna)
        navigation.selectAllInboxes()
        #expect(navigation.sectionInView == MacSidebarSections.favorites)
    }

    // MARK: The Today pane

    @Test func theTodayPaneListsTheComingDaysAndLeavesTheCalendarsViewAlone() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.timed("Dentist", day: 12, 9)
        let defaults = freshDefaults()
        defaults.set(CalendarMode.week.rawValue, forKey: SettingsKeys.calendarMode)
        let pane = CalendarModel.todayPane(
            app: fixture.app, calendar: phoneCalendar(), now: { calendarNow }, defaults: defaults)
        await pane.settled()
        #expect(pane.mode == .agenda)
        #expect(pane.anchorDay == pane.today)
        #expect(pane.showsMiniMonth)
        // The Calendar section's view stays the one chosen there.
        #expect(defaults.string(forKey: SettingsKeys.calendarMode) == CalendarMode.week.rawValue)
        #expect(pane.days.first?.day == pane.today)
        let titles = pane.days.flatMap { $0.timed.map(\.event.title) }
        #expect(titles.contains("Dentist"))
    }

    private func todayPane() async throws -> (CalendarFixture, CalendarModel, (Int) -> Date) {
        let fixture = try await CalendarFixture.make()
        let pane = CalendarModel.todayPane(
            app: fixture.app, calendar: phoneCalendar(), now: { calendarNow }, defaults: freshDefaults())
        await pane.settled()
        let today = fixture.at(day: 10, 0)
        return (fixture, pane, { phoneCalendar().date(byAdding: .day, value: $0, to: today) ?? today })
    }

    @Test func theTodayPaneGrowsForwardAndGetsTodayBackAtTheTop() async throws {
        let (_, pane, day) = try await todayPane()
        // 61 days, then a month more twice: one past its window of 120.
        for _ in 0..<2 {
            pane.extendAgenda(.bottom)
            await pane.settled()
        }
        // Past its window it let go of today; growing at the top brings it back, and no day before.
        #expect(pane.days.first?.day == day(1))
        pane.extendAgenda(.top)
        await pane.settled()
        #expect(pane.days.first?.day == day(0))
        pane.extendAgenda(.top)
        await pane.settled()
        #expect(pane.days.first?.day == day(0))
    }

    @Test func aDayChosenInTheTodayPanesMonthStartsItsAgenda() async throws {
        let (fixture, pane, day) = try await todayPane()
        for chosen in [-45, -3, 100] {
            pane.jump(to: day(chosen))
            await pane.settled()
            #expect(pane.days.first?.day == day(chosen))
            #expect(pane.showsMiniMonth)
        }
        // The month stays open and keeps up with the calendar.
        try await fixture.timed("Dentist", day: 12, 9)
        pane.reload()
        await pane.settled()
        let marked = pane.miniMonthDays.flatMap { $0.timed.map(\.event.title) }
        #expect(marked.contains("Dentist"))
    }
}
#endif
