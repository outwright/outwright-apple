// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// The Mac editor's date and times: the day picked from a month, the start and end chosen from a
/// list of times or typed.
@MainActor @Suite struct EventEditorClockTests {
    private func editor(_ fixture: CalendarFixture, start: Date) async -> EventEditorModel {
        let model = EventEditorModel(
            app: fixture.app, editing: nil, day: nil, start: start, calendar: phoneCalendar(), now: { calendarNow })
        await model.load()
        return model
    }

    @Test func pickingADayKeepsTheTimeAndLength() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture, start: fixture.at(day: 12, 16, 45))
        model.durationMinutes = 90
        model.startDay = fixture.at(day: 20, 0)
        #expect(model.start == fixture.at(day: 20, 16, 45))
        #expect(model.end == fixture.at(day: 20, 18, 15))
    }

    @Test func theStartIsChosenFromEveryHalfHourAndKeepsTheLength() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture, start: fixture.at(day: 12, 16, 45))
        let choices = model.startMinuteChoices
        #expect(choices.first == 0 && choices.last == 23 * 60 + 30)
        #expect(choices.contains(16 * 60 + 45), "the time it has is offered too")
        #expect(model.startMinute == 16 * 60 + 45)
        model.startMinute = 9 * 60
        #expect(model.start == fixture.at(day: 12, 9))
        #expect(model.end == fixture.at(day: 12, 9, 30))
    }

    @Test func theEndIsChosenByLengthFromTheStart() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture, start: fixture.at(day: 12, 23))
        let lengths = model.endLengthChoices
        #expect(lengths.first == 0 && lengths.contains(30) && lengths.contains(60))
        #expect(lengths == lengths.sorted())
        // Past midnight is the next day.
        model.durationMinutes = 90
        #expect(model.end == fixture.at(day: 13, 0, 30))
        #expect(model.endLengthChoices.contains(90))
    }

    @Test func aTypedEndTimeIsTheNextOneAfterTheStart() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture, start: fixture.at(day: 12, 22))
        #expect(model.setEnd(typed: "23:15"))
        #expect(model.end == fixture.at(day: 12, 23, 15))
        #expect(model.setEnd(typed: "1"))
        #expect(model.end == fixture.at(day: 13, 1))
        #expect(!model.setEnd(typed: "soon"))
        #expect(model.end == fixture.at(day: 13, 1))
    }

    @Test func aTypedStartTimeMovesTheStartOnItsDay() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture, start: fixture.at(day: 12, 9))
        #expect(model.setStart(typed: "14.30"))
        #expect(model.start == fixture.at(day: 12, 14, 30))
        #expect(model.end == fixture.at(day: 12, 15))
        #expect(!model.setStart(typed: "25"))
        #expect(model.start == fixture.at(day: 12, 14, 30))
    }

    @Test(arguments: [
        ("9", 540), ("09", 540), ("930", 570), ("0930", 570), ("16:45", 1005), ("16.45", 1005),
        ("4:45 pm", 1005), ("4pm", 960), ("12 am", 0), ("12:30 PM", 750), (" 7:05 ", 425), ("0", 0)
    ])
    func aTypedTimeIsRead(text: String, minutes: Int) {
        #expect(EventEditorModel.minuteOfDay(typed: text) == minutes)
    }

    @Test(arguments: ["", "24", "9:60", "13 pm", "0 am", "abc", "12345", "9::30", "-1", "9:3"])
    func aTypedTimeThatIsNoTimeIsRefused(text: String) {
        #expect(EventEditorModel.minuteOfDay(typed: text) == nil)
    }
}

/// The lists and typed times where the clock or the language is not the plain one.
@MainActor @Suite struct EventEditorClockEdgeTests {
    /// On the day summer time starts, a half hour in the list is the wall time it says.
    @Test func aListedStartIsItsWallTimeOnTheDaySummerTimeStarts() async throws {
        let fixture = try await CalendarFixture.make()
        let model = EventEditorModel(
            app: fixture.app, editing: nil, day: nil, start: stockholmTime(day: 10, 9), calendar: phoneCalendar(),
            now: { calendarNow })
        await model.load()
        var wall = phoneCalendar()
        wall.timeZone = stockholm
        let spring = try #require(wall.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 0)))
        model.startDay = spring
        let four = model.startInstant(minute: 4 * 60)
        #expect(wall.component(.hour, from: four) == 4)
        model.startMinute = 4 * 60
        #expect(model.start == four)
    }

    /// The time the field shows, in the owner's language, is read back as itself.
    @Test(arguments: ["en_US", "en_CA", "sv_SE", "ko_KR", "ja_JP", "ar_EG", "hi_IN", "zh_TW"])
    func aShownTimeIsReadBack(locale: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        for minute in [0, 9 * 60 + 30, 12 * 60, 16 * 60 + 45, 23 * 60 + 59] {
            let instant = Date(timeIntervalSince1970: Double(minute) * 60)
            var style = Date.FormatStyle(date: .omitted, time: .shortened)
            style.timeZone = calendar.timeZone
            style.locale = Locale(identifier: locale)
            let shown = instant.formatted(style)
            #expect(EventEditorModel.minuteOfDay(typed: shown, locale: Locale(identifier: locale)) == minute, "\(shown)")
        }
    }

    @Test func aTypedAmOrPmWithDotsIsRead() {
        #expect(EventEditorModel.minuteOfDay(typed: "9:30 a.m.") == 570)
        #expect(EventEditorModel.minuteOfDay(typed: "4:45 p.m.") == 1005)
    }
}
