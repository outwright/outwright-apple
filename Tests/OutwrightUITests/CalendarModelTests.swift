// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The app on a fake engine with the account `anna@example.org`, whose calendars are "Home" and
/// "Work", and `home@example.org` with "Family"; events are added as the engine would list them.
@MainActor
struct CalendarFixture {
    let world: MailWorld
    let anna: String
    let home: String
    var app: AppModel { world.app }

    static func make(withCalendars: Bool = true) async throws -> CalendarFixture {
        var anna = ""
        var home = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            home = await mail.addAccount("home@example.org")
            guard withCalendars else { return }
            await mail.changeCalendar { [anna, home] calendar in
                calendar.addCalendar("Home", account: anna, color: "#D9534F")
                calendar.addCalendar("Work", account: anna, color: "#2F6FDB", isDefault: true)
                calendar.addCalendar("Family", account: home, color: "#8E44AD")
            }
        }
        return CalendarFixture(world: world, anna: anna, home: home)
    }

    func calendar(_ name: String) async throws -> String {
        try #require(await world.mail.calendar.calendars.first { $0["name"]?.string == name }?["id"]?.string)
    }

    @discardableResult
    func change<Answer: Sendable>(_ body: @Sendable (inout FakeCalendar) -> Answer) async -> Answer {
        await world.mail.changeCalendar(body)
    }

    /// The instant of a wall time in Stockholm on November `day` 2026.
    func at(day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        phoneCalendar().date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))
            ?? .distantPast
    }

    @discardableResult
    func timed(
        _ title: String, day: Int, _ hour: Int, _ minute: Int = 0, minutes: Int = 60, in calendarName: String = "Work"
    ) async throws -> String {
        try await event(title, start: at(day: day, hour, minute), minutes: minutes, in: calendarName)
    }

    @discardableResult
    func event(_ title: String, start: Date, minutes: Int = 60, in calendarName: String = "Work") async throws -> String {
        let cal = try await calendar(calendarName)
        var id = ""
        id = await world.mail.changeCalendar { $0.addEvent(title, calendar: cal, start: start, minutes: minutes) }
        return id
    }

    @discardableResult
    func allDay(_ title: String, day: Int, days: Int = 1, in calendarName: String = "Work") async throws -> String {
        let cal = try await calendar(calendarName)
        let first = String(format: "2026-11-%02d", day)
        let last = String(format: "2026-11-%02d", day + days - 1)
        var id = ""
        id = await world.mail.changeCalendar { $0.addAllDay(title, calendar: cal, first: first, last: last) }
        return id
    }

    /// A calendar model over defaults of its own (`defaults` to share them with another), its first
    /// read done.
    func model(
        _ locale: String = "sv_SE", now: @escaping () -> Date = { calendarNow }, defaults: UserDefaults = freshDefaults()
    ) async -> CalendarModel {
        let model = CalendarModel(app: app, calendar: phoneCalendar(locale), now: now, defaults: defaults)
        await model.settled()
        return model
    }
}

@MainActor @Suite struct CalendarModelTests {
    private func titles(_ day: DayColumn?) -> [String] {
        day?.timed.map(\.event.title) ?? []
    }

    /// What the calendar panes read on moves with the calendar alone: an account's sync moving on
    /// changes nothing they watch, a `calendar` broadcast does.
    @Test func testCalendarPanesReadOnCalendarChangesOnly() async throws {
        let fixture = try await CalendarFixture.make()
        let app = fixture.app
        let told = Told()
        withObservationTracking { _ = app.calendarReads } onChange: { told.mark() }
        await fixture.world.engine.broadcast(
            "sync", .object(["account": .string(fixture.anna), "state": .string("syncing"), "pending": .number(3)]))
        try await fixture.world.until { await MainActor.run { app.engineAccounts.first?.sync.pending == 3 } }
        #expect(app.engineAccounts.first?.sync.pending == 3)
        #expect(!told.marked, "a sync's move is no calendar change")
        await fixture.world.engine.broadcast("calendar", .object([
            "account": .string(fixture.anna), "added": .array([]), "changed": .array([]), "removed": .array([]),
            "calendars": .array([])
        ]))
        try await fixture.world.until { told.marked }
        #expect(told.marked)
    }

    /// Calendar changes in a burst read the calendar one at a time, one more after: never one each.
    @Test func aBurstOfChangesIsTwoReadsAtMost() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        let before = await fixture.world.commands("calendar.list").count
        // The burst comes while the first read is with the engine.
        await fixture.world.mail.hold("calendar.list")
        model.reload()
        try await fixture.world.mail.whenHeld("calendar.list")
        for _ in 0..<5 { model.reload() }
        await fixture.world.mail.release("calendar.list")
        await model.settled()
        #expect(await fixture.world.commands("calendar.list").count - before <= 2)
    }

    /// The days a week shows are read from the engine for the week's window, each occurrence in its day.
    @Test func testWeekShowsOccurrences() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.timed("Stand-up", day: 9, 9)
        try await fixture.timed("Lunch", day: 12, 12)
        try await fixture.timed("Next week", day: 16, 9)
        let model = await fixture.model()
        model.anchorDay = fixture.at(day: 11, 12)
        model.isLandscape = true
        await model.settled()
        #expect(model.days.map { phoneCalendar().component(.day, from: $0.day) } == [9, 10, 11, 12, 13, 14, 15])
        #expect(titles(model.days.first) == ["Stand-up"])
        #expect(titles(model.days.first { $0.day == stockholmTime(day: 12, 0) }) == ["Lunch"])
        #expect(!model.days.flatMap(\.timed).contains { $0.event.title == "Next week" })
        // The week's window is read; other reads (the days around it) may come before or after it.
        let windows = await fixture.world.commands("calendar.events").map {
            ($0.params["from"].flatMap(FakeCalendar.instant), $0.params["to"].flatMap(FakeCalendar.instant))
        }
        #expect(windows.contains { $0.0 == fixture.at(day: 9, 0) && $0.1 == fixture.at(day: 16, 0) })
    }

    /// The tab made at launch, before the engine answers, says nothing failed: it reads once the
    /// engine answers (`calendarReads`), and then shows the calendar.
    @Test func aTabMadeBeforeTheEngineAnsweredWaitsForIt() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.timed("Stand-up", day: 9, 9)
        let early = AppModel(client: fixture.app.client, host: FakeEngineHost())
        let model = CalendarModel(app: early, calendar: phoneCalendar(), now: { calendarNow }, defaults: freshDefaults())
        await model.settled()
        #expect(!model.failed)
        let ready = await fixture.model()
        #expect(ready.hasCalendars && !ready.failed)
    }

    /// The tab made at launch is laid out (its width, the phone on its side, the month, the calendars
    /// shown) before the engine answers: none of that reads, so nothing shows as failed, and once
    /// the engine has answered the calendar shows.
    @Test func layingOutBeforeTheEngineAnsweredShowsNoFailure() async throws {
        let world = try await MailWorld.make(starts: false, prepare: { _ in }) { mail in
            let anna = await mail.addAccount("anna@example.org")
            await mail.changeCalendar { calendar in
                calendar.addCalendar("Work", account: anna, color: "#2F6FDB", isDefault: true)
            }
        }
        let model = CalendarModel(
            app: world.app, calendar: phoneCalendar(), now: { calendarNow }, defaults: freshDefaults())
        model.isRegularWidth = true
        model.isLandscape = true
        model.showsMiniMonth = true
        model.shownCalendars = ["gone"]
        model.shownCalendars = nil
        await model.settled()
        #expect(!model.failed)
        await world.app.startEngine()
        model.reload()
        await model.settled()
        #expect(model.hasCalendars && !model.failed)
    }

    /// A `calendar` broadcast's change shows once the calendar is read again.
    @Test func aChangeOnTheEngineShowsOnReload() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await fixture.timed("Planning", day: 10, 9)
        let model = await fixture.model()
        await fixture.change { $0.change(id, ["title": .string("Planning moved")]) }
        model.reload()
        await model.settled()
        #expect(titles(model.days.first) == ["Planning moved"])
    }

    @Test func filterShowsSubscriptionFailure() async throws {
        let fixture = try await CalendarFixture.make()
        var cal = ""
        cal = await fixture.change { $0.addCalendar("Published", account: nil, failure: "unpublished") }
        let model = await fixture.model()
        #expect(model.subscriptionFailures == [cal: .unpublished])
        #expect(model.subscribedCalendars.map(\.id) == [cal])
    }

    @Test func subscribedCalendarsAreAGroupOfTheirOwn() async throws {
        let fixture = try await CalendarFixture.make()
        var cal = ""
        cal = await fixture.change { $0.addCalendar("Published", account: nil, color: "#2E9E6B") }
        let model = await fixture.model()
        #expect(!model.calendarGroups.contains { group in group.calendars.contains { $0.id == cal } })
        #expect(model.subscribedCalendars.map(\.id) == [cal])
        #expect(model.color(of: cal) == 0x2E9E6B)
    }

    @Test func anAddedSubscriptionIsShownUnderAFilter() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        model.shownCalendars = []
        var cal = ""
        cal = await fixture.change { $0.addCalendar("Published", account: nil) }
        model.added(cal)
        await model.settled()
        #expect(model.shownCalendars == [cal])
        #expect(model.subscribedCalendars.map(\.id) == [cal])
    }

    @Test func opensOnTodayInThreeDay() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        #expect(model.mode == .threeDay)
        #expect(model.anchorDay == fixture.at(day: 10, 0))
        #expect(model.days.map(\.day) == [fixture.at(day: 10, 0), fixture.at(day: 11, 0), stockholmTime(day: 12, 0)])
    }

    @Test func dayColumnsHoldAllDayAndTimed() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.allDay("Conference", day: 10)
        try await fixture.allDay("Trip", day: 11, days: 2)
        try await fixture.timed("Stand-up", day: 10, 9)
        try await fixture.timed("Lunch", day: 11, 12)
        try await fixture.timed("Late", day: 9, 23, minutes: 120)
        let model = await fixture.model()
        let shown = model.days.map { day in (day.allDay.map(\.title), day.timed.map(\.event.title)) }
        #expect(shown.map(\.0) == [["Conference"], ["Trip"], ["Trip"]])
        #expect(shown.map(\.1) == [["Late", "Stand-up"], ["Lunch"], []])
    }

    /// An all-day event over several days is one bar across them, in the first lane free on all of them.
    @Test func multiDayAllDayEventsAreOneBar() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.allDay("Conference", day: 10)
        try await fixture.allDay("Trip", day: 11, days: 2)
        try await fixture.allDay("Fair", day: 10, days: 2)
        let model = await fixture.model()
        let bars = AllDayLayout.bars(model.days).map { [$0.event.title, "\($0.first)-\($0.last)", "\($0.lane)"] }
        // The longer bar first, on top.
        #expect(bars == [["Fair", "0-1", "0"], ["Conference", "0-0", "1"], ["Trip", "1-2", "1"]])
    }

    @Test func overlappingEventsShareWidth() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.timed("A", day: 10, 9)
        try await fixture.timed("B", day: 10, 9, 30)
        try await fixture.timed("C", day: 10, 11)
        try await fixture.timed("D", day: 10, 9, 15, minutes: 30, in: "Home")
        let model = await fixture.model()
        let placed = try #require(model.days.first).timed
        let layout = Dictionary(uniqueKeysWithValues: placed.map { ($0.event.title, [$0.column, $0.columns]) })
        #expect(layout["A"] == [0, 3])
        #expect(layout["D"] == [1, 3])
        #expect(layout["B"] == [2, 3])
        #expect(layout["C"] == [0, 1])
    }

    @Test func filterHidesCalendars() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.timed("Work thing", day: 10, 9)
        try await fixture.timed("Home thing", day: 10, 11, in: "Home")
        try await fixture.timed("Family thing", day: 10, 13, in: "Family")
        let model = await fixture.model()
        #expect(model.calendarGroups.map(\.account.address) == ["anna@example.org", "home@example.org"])
        #expect(model.calendarGroups.map { $0.calendars.map(\.name) } == [["Home", "Work"], ["Family"]])
        #expect(model.days.first?.timed.count == 3)
        model.shownCalendars = [try await fixture.calendar("Work"), try await fixture.calendar("Family")]
        await model.settled()
        #expect(titles(model.days.first) == ["Work thing", "Family thing"])
        let asked = await fixture.world.commands("calendar.events").last?.params["calendars"]
        #expect(asked.map { Set($0.split(separator: ",").map(String.init)) }
            == [try await fixture.calendar("Work"), try await fixture.calendar("Family")])
        model.shownCalendars = nil
        await model.settled()
        #expect(model.days.first?.timed.count == 3)
    }

    @Test func moveAndTodayChangeTheAnchor() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        model.move(by: 1)
        await model.settled()
        #expect(model.anchorDay == fixture.at(day: 11, 0))
        #expect(model.days.first?.day == fixture.at(day: 11, 0))
        model.move(by: -3)
        #expect(model.anchorDay == fixture.at(day: 8, 0))
        model.goToToday()
        #expect(model.anchorDay == fixture.at(day: 10, 0))
        model.mode = .month
        model.step(1)
        #expect(phoneCalendar().dateComponents([.month, .day], from: model.anchorDay) == DateComponents(month: 12, day: 10))
        model.mode = .threeDay
        model.step(-1)
        #expect(phoneCalendar().dateComponents([.month, .day], from: model.anchorDay) == DateComponents(month: 12, day: 9))
    }

    @Test func weekStartsOnLocaleFirstWeekday() async throws {
        let fixture = try await CalendarFixture.make()
        for (locale, weekday) in [("sv_SE", 2), ("en_US", 1)] {
            let model = await fixture.model(locale)
            model.mode = .month
            await model.settled()
            let calendar = phoneCalendar(locale)
            let first = try #require(model.days.first?.day)
            #expect(calendar.component(.weekday, from: first) == weekday)
            #expect(model.days.count % 7 == 0)
            #expect(model.days.contains { $0.day == fixture.at(day: 1, 0) })
            #expect(model.days.contains { $0.day == fixture.at(day: 30, 0) })
            #expect(model.weekdaySymbols.first == calendar.veryShortStandaloneWeekdaySymbols[weekday - 1])
        }
    }

    @Test func monthTitleFollowsAnchor() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model("en_US")
        let months = phoneCalendar("en_US").standaloneMonthSymbols
        #expect(model.monthTitle.contains(months[10]))
        #expect(!model.monthTitle.contains("2026"), "the current year is left out")
        model.move(by: 25)
        #expect(model.monthTitle.contains(months[11]))
        #expect(!model.monthTitle.contains("2026"))
        model.move(by: -400)
        #expect(model.monthTitle.contains("2025"), "another year is shown")
    }

    @Test func monthTitleOmitsTheCurrentYear() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model("en_US")
        #expect(model.monthTitle == "November")
        model.move(by: 60)
        #expect(model.monthTitle.contains("January") && model.monthTitle.contains("2027"))
    }

    /// The agenda is one list around today, a month each way, that grows at whichever end is reached.
    @Test func agendaExtendsBothWays() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        model.mode = .agenda
        await model.settled()
        let today = fixture.at(day: 10, 0)
        let day = { (offset: Int) in phoneCalendar().date(byAdding: .day, value: offset, to: today) ?? today }
        #expect(model.agendaRange == day(-30)...day(30))
        #expect(model.days.first?.day == day(-30))
        #expect(model.days.last?.day == day(30))
        model.extendAgenda(.top)
        await model.settled()
        #expect(model.days.first?.day == day(-60))
        #expect(model.days.last?.day == day(30))
        model.extendAgenda(.bottom)
        await model.settled()
        // 121 days would be one past the window: the first lets go.
        #expect(model.days.first?.day == day(-59))
        #expect(model.days.last?.day == day(60))
        // A day chosen outside the list starts a new one around it.
        model.anchorDay = day(200)
        #expect(model.agendaRange == day(170)...day(230))
    }

    /// A day tapped in the month shown, or in the week shown, is shown at once: the days on screen
    /// are not read from the engine again.
    @Test func testDayTapInRangeDoesNotReload() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.timed("Lunch", day: 12, 12)
        let model = await fixture.model()
        model.mode = .month
        await model.settled()
        let reads = await fixture.world.commands("calendar.events").count
        model.jump(to: fixture.at(day: 20, 0))
        model.jump(to: fixture.at(day: 3, 0))
        await model.settled()
        #expect(await fixture.world.commands("calendar.events").count == reads)
        #expect(model.anchorDay == fixture.at(day: 3, 0))
        #expect(model.days.contains { !$0.timed.isEmpty })

        model.mode = .week
        model.anchorDay = fixture.at(day: 11, 0)
        await model.settled()
        let weekReads = await fixture.world.commands("calendar.events").count
        model.jump(to: fixture.at(day: 13, 0))
        await model.settled()
        #expect(await fixture.world.commands("calendar.events").count == weekReads)
        #expect(titles(model.days.first { $0.day == stockholmTime(day: 12, 0) }) == ["Lunch"])

        // A day in another month is read.
        model.mode = .month
        await model.settled()
        let monthReads = await fixture.world.commands("calendar.events").count
        model.jump(to: fixture.at(day: 28, 0).addingTimeInterval(7 * 86_400))
        await model.settled()
        #expect(await fixture.world.commands("calendar.events").count > monthReads)
    }

    /// A second growth asked while the first reads is not run: it would read from the same end.
    @Test func theAgendaGrowsOnceAtATime() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        model.mode = .agenda
        await model.settled()
        let reads = await fixture.world.commands("calendar.events").count
        model.extendAgenda(.bottom)
        model.extendAgenda(.bottom)
        await model.settled()
        #expect(await fixture.world.commands("calendar.events").count == reads + 1)
        #expect(Set(model.days.map(\.day)).count == model.days.count, "no day twice")
    }

    @Test func agendaKeepsEmptyDays() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.timed("Dentist", day: 13, 8)
        let model = await fixture.model()
        model.mode = .agenda
        await model.settled()
        #expect(model.days.count == 61)
        let shown = Dictionary(uniqueKeysWithValues: model.days.map { ($0.day, $0) })
        #expect(shown[fixture.at(day: 10, 0)]?.isEmpty == true)
        #expect(shown[fixture.at(day: 11, 0)]?.isEmpty == true)
        #expect(titles(shown[fixture.at(day: 13, 0)]) == ["Dentist"])
    }

    @Test func tappedSlotRoundsDownToHalfHour() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        #expect(model.slot(on: stockholmTime(day: 12, 0), minute: 10 * 60 + 47) == fixture.at(day: 12, 10, 30))
        #expect(model.slot(on: stockholmTime(day: 12, 0), minute: 10 * 60 + 29) == fixture.at(day: 12, 10))
        #expect(model.slot(on: stockholmTime(day: 12, 0), minute: -5) == stockholmTime(day: 12, 0))
        #expect(model.slot(on: stockholmTime(day: 12, 0), minute: 24 * 60 + 9) == fixture.at(day: 12, 23, 30))
        let calendar = phoneCalendar()
        // 02:30 on the spring day doesn't exist: the slot is the first time after the gap, 03:00 summer time.
        let spring = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 29)))
        #expect(model.slot(on: spring, minute: 150) == utcTime(2026, 3, 29, 1, 0))
        // 02:30 on the autumn day comes twice: the first, in summer time.
        let autumn = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 25)))
        #expect(model.slot(on: autumn, minute: 150) == utcTime(2026, 10, 25, 0, 30))
    }

    /// A kept choice of calendars that no longer exist is dropped: the calendar shows every calendar.
    @Test func aChosenCalendarThatWentIsForgotten() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.timed("Family thing", day: 10, 13, in: "Family")
        let defaults = freshDefaults()
        let home = try await fixture.calendar("Home")
        let first = await fixture.model(defaults: defaults)
        first.shownCalendars = [home]
        await fixture.change { $0.calendars.removeAll { $0["id"]?.string == home } }
        let again = await fixture.model(defaults: defaults)
        #expect(again.shownCalendars == nil)
        #expect(titles(again.days.first) == ["Family thing"])
        #expect(defaults.object(forKey: SettingsKeys.shownCalendars) == nil)
    }

    /// The calendars shown, set where the phone keeps them behind an open calendar (an upgrade's
    /// handover finding them again), show at its next reload.
    @Test func calendarsShownBehindTheModelShowAtTheNextReload() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.timed("Family thing", day: 10, 13, in: "Family")
        let defaults = freshDefaults()
        let model = await fixture.model(defaults: defaults)
        #expect(model.shownCalendars == nil)
        let home = try await fixture.calendar("Home")
        defaults.set([home], forKey: SettingsKeys.shownCalendars)
        model.reload()
        await model.settled()
        #expect(model.shownCalendars == [home])
        #expect(titles(model.days.first).isEmpty)
    }

    /// The agenda holds at most a window of days: growing at one end lets go of the other, and it
    /// stops at its furthest reach.
    @Test func agendaSlidesAndStopsAtItsReach() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.timed("Dentist", day: 13, 8)
        let model = await fixture.model()
        model.mode = .agenda
        await model.settled()
        let calendar = phoneCalendar()
        let span = {
            calendar.dateComponents([.day], from: model.agendaRange.lowerBound, to: model.agendaRange.upperBound).day ?? 0
        }
        for _ in 0..<5 {
            model.extendAgenda(.bottom)
            await model.settled()
        }
        #expect(span() + 1 <= CalendarModel.agendaWindow)
        #expect(model.days.count == span() + 1)
        #expect(model.days.first?.day == model.agendaRange.lowerBound)
        #expect(model.days.last?.day == model.agendaRange.upperBound)
        for _ in 0..<5 {
            model.extendAgenda(.top)
            await model.settled()
        }
        #expect(span() + 1 <= CalendarModel.agendaWindow)
        #expect(model.days.first { $0.day == fixture.at(day: 13, 0) }?.timed.count == 1, "spliced days hold their events")
        for _ in 0..<200 {
            model.extendAgenda(.bottom)
            await model.settled()
        }
        let reach = calendar.date(byAdding: .day, value: CalendarModel.agendaReach, to: fixture.at(day: 10, 0))
        #expect(model.agendaRange.upperBound == reach)
        #expect(span() + 1 <= CalendarModel.agendaWindow)
    }

    /// The month opened under the title is read once, and again when the engine's calendar changes.
    @Test func theMiniMonthIsReadWhenItOpensAndWhenTheCalendarChanges() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        model.showsMiniMonth = true
        model.stepMiniMonth(1)
        await model.settled()
        #expect(phoneCalendar().component(.month, from: model.miniMonth) == 12)
        let december = { (day: Int) in
            phoneCalendar().date(from: DateComponents(year: 2026, month: 12, day: day)) ?? .distantPast
        }
        #expect(model.miniMonthDays.contains { $0.day == december(24) })
        let work = try await fixture.calendar("Work")
        await fixture.change { $0.addAllDay("Eve", calendar: work, first: "2026-12-24", last: "2026-12-24") }
        model.reload()
        await model.settled()
        #expect(model.miniMonthDays.first { $0.day == december(24) }?.allDay.count == 1)
    }

    @Test func viewAndCalendarsSurviveRelaunch() async throws {
        let fixture = try await CalendarFixture.make()
        let defaults = freshDefaults()
        let first = await fixture.model(defaults: defaults)
        let work = try await fixture.calendar("Work")
        first.mode = .agenda
        first.weekMode = .workWeek
        first.shownCalendars = [work]
        let again = await fixture.model(defaults: defaults)
        #expect(again.mode == .agenda)
        #expect(again.weekMode == .workWeek)
        #expect(again.shownCalendars == [work])
        first.shownCalendars = nil
        #expect(await fixture.model(defaults: defaults).shownCalendars == nil)
    }

    /// A view and week stored after the model exists (a restored setup) are followed at once; a
    /// launch argument's view stays until the stored view changes.
    @Test func theCalendarFollowsARestoredView() async throws {
        let fixture = try await CalendarFixture.make()
        let defaults = freshDefaults()
        defaults.set(CalendarMode.month.rawValue, forKey: SettingsKeys.calendarMode)
        fixture.app.initialCalendarMode = .agenda
        let model = await fixture.model(defaults: defaults)
        let watch = Task { await model.observeSettings() }
        defer { watch.cancel() }
        defaults.set(true, forKey: "somethingElse")
        // What a change to another setting makes the model do, done here before the check.
        model.followStoredSettings()
        #expect(model.mode == .agenda)
        defaults.set(CalendarMode.day.rawValue, forKey: SettingsKeys.calendarMode)
        // Once the day shows, the watch has read the stored settings and listens for changes.
        try await waitUntil("the day shown") { model.mode == .day }
        // Only a delivered change notice brings this one in.
        defaults.set(WeekMode.workWeek.rawValue, forKey: SettingsKeys.calendarWeekMode)
        try await waitUntil("the work week shown") { model.weekMode == .workWeek }
    }

    /// On a wide screen with nothing stored, a restored week is a chosen view: turning the screen
    /// narrow keeps it instead of going back to the narrow default.
    @Test func aRestoredWeekOnAWideScreenStaysChosen() async throws {
        let fixture = try await CalendarFixture.make()
        let defaults = freshDefaults()
        let model = await fixture.model(defaults: defaults)
        model.isRegularWidth = true
        #expect(model.mode == .week)
        defaults.set(CalendarMode.week.rawValue, forKey: SettingsKeys.calendarMode)
        model.followStoredSettings()
        model.isRegularWidth = false
        #expect(model.mode == .week)
    }

    /// A subscribed calendar alone is shown, but nothing can be added to it.
    @Test func subscriptionAloneAddsNothing() async throws {
        let bare = try await CalendarFixture.make(withCalendars: false)
        await bare.change { $0.addCalendar("Work", account: nil) }
        let model = await bare.model()
        #expect(model.hasCalendars)
        #expect(!model.canAddEvents)
        #expect(try await CalendarFixture.make().model().canAddEvents)
    }

    @Test func anchorFollowsTodayOverMidnight() async throws {
        let fixture = try await CalendarFixture.make()
        let clock = TestClock()
        let model = await fixture.model(now: { clock.now })
        let scrolls = model.nowScrolls
        clock.now = fixture.at(day: 11, 0, 30)
        model.reload()
        await model.settled()
        #expect(model.anchorDay == fixture.at(day: 11, 0))
        #expect(model.days.first?.day == fixture.at(day: 11, 0))
        #expect(model.nowScrolls > scrolls, "the grid goes back to now")

        model.move(by: 2)
        clock.now = fixture.at(day: 12, 7)
        model.reload()
        await model.settled()
        #expect(model.anchorDay == fixture.at(day: 13, 0), "a day the owner moved to stays")
    }

    @Test func returningToTheFrontFindsToday() async throws {
        let fixture = try await CalendarFixture.make()
        let clock = TestClock()
        let model = await fixture.model(now: { clock.now })
        clock.now = fixture.at(day: 11, 7)
        let scrolls = model.nowScrolls
        model.sceneBecameActive()
        await model.settled()
        #expect(model.anchorDay == fixture.at(day: 11, 0))
        #expect(model.nowScrolls > scrolls)
    }

    @Test func todayIsTheAppsClock() async throws {
        let fixture = try await CalendarFixture.make()
        let clock = TestClock()
        clock.now = fixture.at(day: 12, 23, 57)
        fixture.app.now = { clock.now }
        try await fixture.timed("Stand-up", day: 13, 9)
        let model = CalendarModel(app: fixture.app, calendar: phoneCalendar(), defaults: freshDefaults())
        #expect(model.anchorDay == stockholmTime(day: 12, 0))
        clock.now = fixture.at(day: 13, 0, 3)
        model.sceneBecameActive()
        await model.settled()
        #expect(model.anchorDay == fixture.at(day: 13, 0), "the app's clock passed midnight")
        #expect(model.isToday(fixture.at(day: 13, 0)) && !model.isToday(fixture.at(day: 12, 0)), "today is the new day")
        #expect(model.days.contains { $0.day == fixture.at(day: 13, 0) && !$0.isEmpty }, "the new day's event is in its column")
    }

    @Test func theFirstReadFillsTheDays() async throws {
        let fixture = try await CalendarFixture.make()
        try await fixture.timed("Dentist", day: 13, 8)
        fixture.app.initialCalendarMode = .agenda
        let model = CalendarModel(app: fixture.app, calendar: phoneCalendar(), now: { calendarNow }, defaults: freshDefaults())
        await model.settled()
        #expect(model.days.contains { $0.day == fixture.at(day: 13, 0) && !$0.isEmpty })
        #expect(!model.calendarGroups.isEmpty)
        fixture.app.initialCalendarMode = .threeDay
        let grid = CalendarModel(app: fixture.app, calendar: phoneCalendar(), now: { calendarNow }, defaults: freshDefaults())
        await grid.settled()
        #expect(grid.days.count == 3)
    }

    @Test func wallMinutesOnClockChangeDays() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        let calendar = phoneCalendar()
        let autumn = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 25)))
        // 02:30 summer time, then 02:30 winter time an hour later: the same line on the grid.
        #expect(model.minutes(of: utcTime(2026, 10, 25, 0, 30), on: autumn) == 150)
        #expect(model.minutes(of: utcTime(2026, 10, 25, 1, 30), on: autumn) == 150)
        #expect(model.minutes(of: utcTime(2026, 10, 25, 22), on: autumn) == 23 * 60)
        let spring = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 29)))
        #expect(model.minutes(of: utcTime(2026, 3, 29, 0, 59), on: spring) == 60 + 59)
        #expect(model.minutes(of: utcTime(2026, 3, 29, 1, 30), on: spring) == 3 * 60 + 30)
        #expect(model.minutes(of: utcTime(2026, 3, 28, 20), on: spring) == 0, "before the day: its top")
        #expect(model.minutes(of: utcTime(2026, 3, 30, 1), on: spring) == 24 * 60, "after the day: its bottom")
    }

    @Test func repeatedHourEventsGetTheirOwnColumns() async throws {
        let fixture = try await CalendarFixture.make()
        for (title, hour) in [("Summer time", 0), ("Winter time", 1)] {
            try await fixture.event(title, start: utcTime(2026, 10, 25, hour), minutes: 30)
        }
        let model = await fixture.model()
        model.mode = .day
        model.anchorDay = utcTime(2026, 10, 25, 12)
        await model.settled()
        let placed = try #require(model.days.first).timed
        #expect(placed.count == 2)
        #expect(Set(placed.map(\.column)) == [0, 1])
        #expect(placed.allSatisfy { $0.columns == 2 })
    }

    @Test func hourLabelsNeverRepeatOnAClockChangeDay() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        for day in [utcTime(2026, 3, 29, 12), utcTime(2026, 10, 25, 12)] {
            model.anchorDay = day
            let labels = (1..<24).map(model.hourLabel)
            #expect(Set(labels).count == 23)
        }
    }

    @Test func refusedEventsAreCountedPerCalendar() async throws {
        let fixture = try await CalendarFixture.make()
        var cal = ""
        let anna = fixture.anna
        cal = await fixture.change { $0.addCalendar("Shared", account: anna, refused: 2) }
        let model = await fixture.model()
        #expect(model.refusedCounts == [cal: 2])
    }

    @Test func reminderTapWaitsForComposeAndClosesAPersonCard() throws {
        let app = AppModel()
        let request = EventRequest(event: "e1", occurrence: nil)
        app.compose(.new)
        app.showEvent(request)
        #expect(app.eventToShow == nil, "a sheet can't open over compose")
        #expect(app.composeRequest != nil, "the mail being written stays")
        app.composeRequest = nil
        app.openPending()
        #expect(app.eventToShow == request)

        app.eventToShow = nil
        app.personToShow = PersonRequest(contact: "c1")
        app.showEvent(request)
        #expect(app.personToShow == nil, "the person card closes")
        app.openPending()
        #expect(app.eventToShow == request)
        #expect(app.selectedTab == .calendar)
    }

    @Test func bannerGoesWhenReadingWorksAgain() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        await fixture.change { $0.failing["calendar.events"] = "server_failed" }
        model.move(by: 1)
        await model.settled()
        #expect(model.failed)
        await fixture.change { $0.failing["calendar.events"] = nil }
        model.move(by: 1)
        await model.settled()
        #expect(!model.failed, "a read that works again clears the banner")
    }

    /// A month that could not be read stops showing the banner once it is closed.
    @Test func closingTheMonthClearsItsFailure() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        model.showsMiniMonth = true
        await fixture.change { $0.failing["calendar.events"] = "server_failed" }
        model.stepMiniMonth(1)
        await model.settled()
        #expect(model.failed)
        await fixture.change { $0.failing["calendar.events"] = nil }
        model.showsMiniMonth = false
        #expect(!model.failed)
    }

    @Test func titleAndDayFollowAZoneChange() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model("en_US")
        model.anchorDay = fixture.at(day: 1, 12)
        // Far east: 1 November starts while it is still 31 October in Stockholm.
        let far = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        model.calendar.timeZone = far
        model.reload()
        await model.settled()
        var there = phoneCalendar("en_US")
        there.timeZone = far
        #expect(there.dateComponents([.month, .day], from: model.anchorDay) == DateComponents(month: 11, day: 1))
        #expect(model.monthTitle.contains(there.standaloneMonthSymbols[10]))
        // Far west: the chosen day stays the chosen day, not the evening before.
        let west = try #require(TimeZone(identifier: "America/New_York"))
        model.calendar.timeZone = west
        model.reload()
        await model.settled()
        there.timeZone = west
        #expect(there.dateComponents([.month, .day], from: model.anchorDay) == DateComponents(month: 11, day: 1))
    }

    /// Where a day starts at 01:00 (the clocks go forward at midnight), the days after it still
    /// start at midnight: a timed event on the next day shows in Month, Week and Agenda.
    @Test(arguments: [("America/Santiago", 9, 6), ("Africa/Cairo", 4, 24)])
    func testEventAfterMidnightDSTShows(zoneName: String, month: Int, day: Int) async throws {
        let zone = try #require(TimeZone(identifier: zoneName))
        var there = phoneCalendar()
        there.timeZone = zone
        func at(_ day: Int, _ hour: Int) -> Date {
            there.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)) ?? .distantPast
        }
        let fixture = try await CalendarFixture.make()
        try await fixture.event("After the change", start: at(day + 1, 10))
        let clock = TestClock()
        clock.now = at(day - 2, 12)
        let model = await fixture.model(now: { clock.now })
        model.calendar.timeZone = zone
        model.reload()
        await model.settled()
        let shownDay = there.startOfDay(for: at(day + 1, 10))
        func shows() -> Bool {
            model.days.contains { $0.day == shownDay && $0.timed.contains { $0.event.title == "After the change" } }
        }
        for mode in [CalendarMode.month, .week, .agenda] {
            model.mode = mode
            model.anchorDay = at(day + 1, 12)
            await model.settled()
            #expect(shows(), "\(zoneName) \(mode)")
        }
    }

    @Test func sheetsWithNothingUnsavedCloseForAReminder() throws {
        let app = AppModel()
        let request = EventRequest(event: "e1", occurrence: nil)
        let filter = UUID()
        app.localSheet(filter, isOpen: true)
        let closes = app.localSheetCloses
        app.showEvent(request)
        #expect(app.eventToShow == nil, "not over the open filter")
        #expect(app.localSheetCloses > closes, "the filter is asked to close")
        app.localSheet(filter, isOpen: false)
        app.openPending()
        #expect(app.eventToShow == request)
    }

    @Test func todayStaysTodayAfterAZoneChange() async throws {
        let fixture = try await CalendarFixture.make()
        let clock = TestClock()
        // 1 November 02:00 in Stockholm is 31 October 20:00 in New York.
        clock.now = fixture.at(day: 1, 2)
        let model = await fixture.model("en_US", now: { clock.now })
        let west = try #require(TimeZone(identifier: "America/New_York"))
        model.calendar.timeZone = west
        model.reload()
        await model.settled()
        var there = phoneCalendar("en_US")
        there.timeZone = west
        #expect(there.dateComponents([.month, .day], from: model.anchorDay) == DateComponents(month: 10, day: 31))
        #expect(model.isToday(model.anchorDay))
    }

    @Test func colourOverrideWins() async throws {
        let fixture = try await CalendarFixture.make()
        let work = try await fixture.calendar("Work")
        let defaults = freshDefaults()
        let model = await fixture.model(defaults: defaults)
        #expect(model.color(of: work) == 0x2F6FDB)
        model.setColor(0xC2478A, of: work)
        await model.settled()
        #expect(model.color(of: work) == 0xC2478A)
        let listed = model.calendarGroups.flatMap(\.calendars).first { $0.id == work }
        #expect(listed?.colorValue == 0xC2478A, "the drawer's row shows it too")
        // Kept across launches.
        #expect(await fixture.model(defaults: defaults).color(of: work) == 0xC2478A)
        // Back to the server's colour.
        model.setColor(nil, of: work)
        await model.settled()
        #expect(model.color(of: work) == 0x2F6FDB)
        #expect(await fixture.model(defaults: defaults).color(of: work) == 0x2F6FDB)
    }
}

/// Whether an observation was told of a change, from whichever task tells it.
private final class Told: @unchecked Sendable {
    private let lock = NSLock()
    private var told = false
    func mark() { lock.withLock { told = true } }
    var marked: Bool { lock.withLock { told } }
}
