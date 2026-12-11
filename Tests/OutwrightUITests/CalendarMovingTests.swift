// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// Moving about the calendar (a week's days, a day chosen, the agenda scrolled) and the editor's
/// all-day switch turned back off.
@MainActor @Suite struct CalendarMovingTests {
    /// The week from the locale's first day: Monday in Sweden, Sunday in the United States.
    @Test func aWeekStartsOnTheLocalesFirstDay() async throws {
        let fixture = try await CalendarFixture.make()
        let swedish = await fixture.model("sv_SE")
        let week = swedish.week(of: stockholmTime(day: 12, 15))
        #expect(week.first == stockholmTime(day: 9, 0))
        #expect(week.last == stockholmTime(day: 15, 0))

        let american = await fixture.model("en_US")
        #expect(american.week(of: stockholmTime(day: 12, 15)).first == stockholmTime(day: 8, 0))
        #expect(american.week(of: stockholmTime(day: 8, 0)).first == stockholmTime(day: 8, 0))
    }

    @Test func choosingADayShowsItAndClosesTheMonth() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        model.showsMiniMonth = true
        let jumps = model.jumps
        model.jump(to: stockholmTime(day: 20, 0))
        #expect(model.anchorDay == stockholmTime(day: 20, 0))
        #expect(!model.showsMiniMonth)
        #expect(model.jumps == jumps + 1)
    }

    @Test func openingADayShowsThatDayAlone() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        model.mode = .week
        model.openDay(stockholmTime(day: 13, 0))
        #expect(model.mode == .day)
        #expect(model.anchorDay == stockholmTime(day: 13, 0))
    }

    /// Scrolling the agenda moves the anchor without a jump, so the list is not scrolled back.
    @Test func scrollingTheAgendaMovesTheAnchorWithoutAJump() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        let jumps = model.jumps
        model.scrolled(to: stockholmTime(day: 16, 0))
        #expect(model.anchorDay == stockholmTime(day: 16, 0))
        #expect(model.jumps == jumps)
    }

    /// All day off again: the hours it had come back, or 9 to 10 for an event that never had any.
    @Test func allDayOffGivesBackTheHours() async throws {
        let fixture = try await CalendarFixture.make()
        let model = EventEditorModel(
            app: fixture.app, editing: nil, day: nil, start: fixture.at(day: 14, 13, 30), scope: .event,
            calendar: phoneCalendar(), now: { calendarNow })
        await model.load()
        let (start, end) = (model.start, model.end)
        model.isAllDay = true
        model.isAllDay = false
        #expect(model.start == start)
        #expect(model.end == end)
        #expect(model.details.reminder == 15)
    }

    @Test func anAllDayEventMadeTimedRunsFromNineToTen() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await fixture.allDay("Trip", day: 11, days: 2)
        let model = EventEditorModel(
            app: fixture.app, editing: EventRequest(event: id, occurrence: nil), day: nil, start: nil, scope: .event,
            calendar: phoneCalendar(), now: { calendarNow })
        await model.load()
        #expect(model.isAllDay)
        model.isAllDay = false
        #expect(model.start == fixture.at(day: 11, 9))
        #expect(model.end == fixture.at(day: 11, 10))
        #expect(model.pickerZone == model.zone)
    }

    /// An all-day event moved keeps its number of days.
    @Test func anAllDayEventMovedKeepsItsDays() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await fixture.allDay("Trip", day: 11, days: 2)
        let model = EventEditorModel(
            app: fixture.app, editing: EventRequest(event: id, occurrence: nil), day: nil, start: nil, scope: .event,
            calendar: phoneCalendar(), now: { calendarNow })
        await model.load()
        model.start = stockholmTime(day: 20, 0)
        #expect(model.end == stockholmTime(day: 21, 0))
        #expect(model.pickerZone == phoneCalendar().timeZone)
    }

    @Test func wallTimesAreCountedApart() {
        let start = EventTime.zoned(Cal.wall(2026, 3, 29, 1), zone: "Europe/Stockholm")
        let end = EventTime.zoned(Cal.wall(2026, 3, 29, 4), zone: "Europe/Stockholm")
        // Wall time: three hours on the clock, though only two pass on the day summer time starts.
        #expect(EditorTimes.distance(from: start, to: end) == 3 * 3_600)
        #expect(EditorTimes.distance(from: .date(year: 2026, month: 3, day: 1), to: .date(year: 2026, month: 3, day: 2))
            == 86_400)
        #expect(EditorTimes.distance(from: .floating(DateComponents(year: 300_000_000)), to: end) == nil)
        let utc = EditorTimes.make(like: .utc(.distantPast), at: stockholmTime(day: 10, 9), phone: phoneCalendar())
        #expect(utc == .utc(stockholmTime(day: 10, 9)))
    }
}
