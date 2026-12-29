// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The calendar tab as the owner moves about it: what it says before and after the calendars are
/// read, the days laid out, the calendars hidden, the anchor moved, the week in landscape, and a
/// change on the engine. One fixture; each step makes a model on it.
@MainActor @Suite struct CalendarScenarioTests {
    private func titles(_ day: DayColumn?) -> [String] {
        day?.timed.map(\.event.title) ?? []
    }

    private func shownDays(_ model: CalendarModel, _ locale: String = "sv_SE") -> [Int] {
        model.days.map { phoneCalendar(locale).component(.day, from: $0.day) }
    }

    @Test(.scenario) func theCalendarThroughAnOwnersSession() async throws {
        let fixture = try await CalendarFixture.make()
        defer { fixture.world.close() }
        try await fixture.allDay("Conference", day: 10)
        try await fixture.allDay("Trip", day: 11, days: 2)
        try await fixture.allDay("Fair", day: 10, days: 2)
        let standUp = try await fixture.timed("Stand-up", day: 10, 9)
        try await fixture.timed("Lunch", day: 11, 12)
        try await fixture.timed("Late", day: 9, 23, minutes: 120)
        try await fixture.timed("Review", day: 10, 11)
        try await fixture.timed("B", day: 10, 9, 30)
        try await fixture.timed("D", day: 10, 9, 15, minutes: 30, in: "Home")
        try await fixture.timed("Family thing", day: 10, 13, in: "Family")

        try await step("before the calendars are read none is claimed, nor are new events refused") {
            let early = try await MailWorld.make(starts: false, prepare: { _ in }, { mail in
                let anna = await mail.addAccount("anna@example.org")
                await mail.changeCalendar { calendar in calendar.addCalendar("Work", account: anna, color: "#2F6FDB") }
            })
            defer { early.close() }
            let model = CalendarModel(app: early.app)
            await model.settled()
            #expect(!model.saysNoCalendars && !model.refusesNewEvents)
        }
        try await step("read with none they are said to be missing, and with some neither is said") {
            let bare = try await CalendarFixture.make(withCalendars: false)
            defer { bare.world.close() }
            let none = CalendarModel(app: bare.app)
            none.reload()
            await none.settled()
            #expect(none.saysNoCalendars && none.refusesNewEvents)
            let some = CalendarModel(app: fixture.app)
            some.reload()
            await some.settled()
            #expect(!some.saysNoCalendars && !some.refusesNewEvents)
        }

        let model = await fixture.model()
        try await step("it opens on today, three days, the all-day events as bars and the timed ones by day") {
            #expect(model.mode == .threeDay)
            #expect(model.days.map(\.day) == [fixture.at(day: 10, 0), fixture.at(day: 11, 0), fixture.at(day: 12, 0)])
            #expect(model.days.map { $0.allDay.map(\.title).sorted() } == [["Conference", "Fair"], ["Fair", "Trip"], ["Trip"]])
            #expect(titles(model.days[1]) == ["Lunch"])
            #expect(titles(model.days[0]).contains("Late"), "an event from the evening before runs into the day")
            let bars = AllDayLayout.bars(model.days).map { [$0.event.title, "\($0.first)-\($0.last)", "\($0.lane)"] }
            #expect(bars == [["Fair", "0-1", "0"], ["Conference", "0-0", "1"], ["Trip", "1-2", "1"]])
        }
        try await step("events that overlap share the width, the rest have it whole") {
            let layout = Dictionary(uniqueKeysWithValues: model.days[0].timed.map { ($0.event.title, [$0.column, $0.columns]) })
            #expect(layout["Stand-up"] == [0, 3] && layout["D"] == [1, 3] && layout["B"] == [2, 3])
            #expect(layout["Review"] == [0, 1])
        }
        try await step("hiding a calendar takes its events away, and showing all brings them back") {
            #expect(model.calendarGroups.map { $0.calendars.map(\.name) } == [["Home", "Work"], ["Family"]])
            let work = try await fixture.calendar("Work")
            let family = try await fixture.calendar("Family")
            model.shownCalendars = [work, family]
            await model.settled()
            #expect(!titles(model.days[0]).contains("D") && titles(model.days[0]).contains("Family thing"))
            let asked = await fixture.world.commands("calendar.events").last?.params["calendars"]
            #expect(asked.map { Set($0.split(separator: ",").map(String.init)) } == [work, family])
            model.shownCalendars = nil
            await model.settled()
            #expect(titles(model.days[0]).contains("D"))
        }
        try await step("moving by days, to today, by month and back moves the anchor") {
            model.move(by: 1)
            await model.settled()
            #expect(model.anchorDay == fixture.at(day: 11, 0))
            model.goToToday()
            #expect(model.anchorDay == fixture.at(day: 10, 0))
            model.mode = .month
            model.step(1)
            #expect(phoneCalendar().dateComponents([.month, .day], from: model.anchorDay) == DateComponents(month: 12, day: 10))
            model.mode = .threeDay
            model.goToToday()
        }
        try await step("a day chosen closes the month, a day opened shows it alone, scrolling the agenda makes no jump") {
            model.showsMiniMonth = true
            let jumps = model.jumps
            model.jump(to: stockholmTime(day: 20, 0))
            #expect(model.anchorDay == stockholmTime(day: 20, 0) && !model.showsMiniMonth && model.jumps == jumps + 1)
            model.mode = .week
            model.openDay(stockholmTime(day: 13, 0))
            #expect(model.mode == .day && model.anchorDay == stockholmTime(day: 13, 0))
            let before = model.jumps
            model.scrolled(to: stockholmTime(day: 16, 0))
            #expect(model.anchorDay == stockholmTime(day: 16, 0) && model.jumps == before)
            model.mode = .threeDay
            model.goToToday()
        }
        try await step("the week starts on the locale's first day, Monday or Sunday") {
            let swedish = await fixture.model("sv_SE")
            let week = swedish.week(of: stockholmTime(day: 12, 15))
            #expect(week.first == stockholmTime(day: 9, 0) && week.last == stockholmTime(day: 15, 0))
            let american = await fixture.model("en_US")
            #expect(american.week(of: stockholmTime(day: 12, 15)).first == stockholmTime(day: 8, 0))
            #expect(american.week(of: stockholmTime(day: 8, 0)).first == stockholmTime(day: 8, 0))
        }
        try await step("in landscape the week, or the work week, is around the anchor, across a month and a clock change") {
            let landscape = await fixture.model()
            landscape.anchorDay = fixture.at(day: 11, 12)
            landscape.isLandscape = true
            await landscape.settled()
            #expect(shownDays(landscape) == [9, 10, 11, 12, 13, 14, 15])
            landscape.weekMode = .workWeek
            await landscape.settled()
            #expect(shownDays(landscape) == [9, 10, 11, 12, 13])
            landscape.anchorDay = fixture.at(day: 15, 12)
            await landscape.settled()
            #expect(shownDays(landscape) == [9, 10, 11, 12, 13], "a Sunday shows that Monday's week")
            landscape.weekMode = .week
            landscape.anchorDay = try #require(
                phoneCalendar().date(from: DateComponents(year: 2026, month: 10, day: 28, hour: 12)))
            await landscape.settled()
            #expect(shownDays(landscape) == [26, 27, 28, 29, 30, 31, 1])
            // The clocks go back on Sunday 25 October 2026 in Stockholm.
            landscape.anchorDay = try #require(
                phoneCalendar().date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 12)))
            await landscape.settled()
            #expect(shownDays(landscape) == [19, 20, 21, 22, 23, 24, 25])
            #expect(landscape.days.allSatisfy { phoneCalendar().component(.hour, from: $0.day) == 0 })
            let american = await fixture.model("en_US")
            american.anchorDay = fixture.at(day: 11, 12)
            american.isLandscape = true
            await american.settled()
            #expect(shownDays(american, "en_US") == [8, 9, 10, 11, 12, 13, 14])
        }
        try await step("a swipe moves a week in landscape, and turning back keeps the view on the same dates") {
            let swiping = await fixture.model()
            swiping.mode = .threeDay
            swiping.anchorDay = fixture.at(day: 11, 12)
            swiping.isLandscape = true
            swiping.step(1)
            swiping.isLandscape = false
            #expect(swiping.mode == .threeDay)
            await swiping.settled()
            #expect(shownDays(swiping) == [18, 19, 20])
            for mode in CalendarMode.allCases {
                swiping.mode = mode
                swiping.anchorDay = fixture.at(day: 11, 12)
                swiping.isLandscape = true
                #expect(swiping.showsWeek)
                await swiping.settled()
                #expect(shownDays(swiping) == [9, 10, 11, 12, 13, 14, 15])
                swiping.isLandscape = false
            }
        }
        try await step("a wide screen defaults to the week, and a view once chosen is kept") {
            let wide = await fixture.model()
            #expect(!wide.offeredModes.contains(.week))
            wide.isRegularWidth = true
            #expect(wide.mode == .week && wide.showsWeek)
            await wide.settled()
            #expect(wide.days.count == 7)
            wide.mode = .workWeek
            await wide.settled()
            #expect(wide.days.count == 5)
            let defaults = freshDefaults()
            await fixture.model(defaults: defaults).mode = .day
            let chosen = await fixture.model(defaults: defaults)
            chosen.isRegularWidth = true
            #expect(chosen.mode == .day)
        }
        try await step("a change on the engine shows once the calendar is read again") {
            await fixture.change { $0.change(standUp, ["title": .string("Stand-up moved")]) }
            model.reload()
            await model.settled()
            #expect(titles(model.days[0]).contains("Stand-up moved"))
            // A read begun while settled waits for the one under way: settled waits for it too.
            let engine = fixture.world.engine
            engine.hold("calendar.events")
            model.reload()
            try await engine.whenHeld("calendar.events")
            func reads() async -> Int { await engine.commands.filter { $0.command == "calendar.events" }.count }
            let before = await reads()
            // Runs once settled waits: a newer read, then the held one let go.
            Task {
                model.reload()
                engine.release("calendar.events")
            }
            await model.settled()
            #expect(await reads() > before, "settled waits for the read begun meanwhile")
        }
    }
}
