// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// An event written, as the owner does it: what a new one starts from, the times and days, the
/// pickers, the repeat, the guests, a series edited, and what is sent to the engine on each save.
/// One fixture; each step opens an editor on it.
@MainActor @Suite struct EventEditorScenarioTests {
    private func editor(
        _ fixture: CalendarFixture, editing: EventRequest? = nil, day: Date? = nil, start: Date? = nil,
        scope: EventScope = .event, now: @escaping () -> Date = { calendarNow }
    ) async -> EventEditorModel {
        let model = EventEditorModel(
            app: fixture.app, editing: editing, day: day, start: start, scope: scope, calendar: phoneCalendar(), now: now)
        await model.load()
        return model
    }

    private func saved(_ fixture: CalendarFixture) async throws -> [String: String] {
        try #require(await fixture.world.mail.calendar.saves.last)
    }

    private func savedRule(_ fixture: CalendarFixture) async throws -> RecurrenceRule? {
        FakeCalendar.rule(try await saved(fixture)["rule_parts"])
    }

    private func days(_ weekdays: Int...) -> [WeekdayNum] { weekdays.map { WeekdayNum(weekday: $0) } }

    private func whole(_ id: String) -> EventRequest { EventRequest(event: id, occurrence: nil) }

    /// A series in Stockholm at 9 from `day` that repeats by `rule`, as the engine opens it: in parts,
    /// or only as `text` for a rule the app can't read.
    private func series(
        _ fixture: CalendarFixture, day: Int, rule: RecurrenceRule?, text: String? = nil, exceptions: Bool = false
    ) async throws -> String {
        let cal = try await fixture.calendar("Work")
        let date = String(format: "2026-11-%02d", day)
        let start = phoneCalendar().date(from: DateComponents(year: 2026, month: 11, day: day, hour: 9)) ?? .distantPast
        let edit: [String: JSONValue] = [
            "calendar": .string(cal), "title": .string("Series"), "start": .string(date + "T09:00:00[Europe/Stockholm]"),
            "end": .string(date + "T10:00:00[Europe/Stockholm]"), "show_as": .string("busy"),
            "rule": text.map(JSONValue.string) ?? .null, "rule_parts": try JSONValue.of(rule),
            "series": .bool(true), "exceptions": .bool(exceptions), "zone": .string("Europe/Stockholm")
        ]
        return await fixture.change { calendar in
            let id = calendar.addEvent("Series", calendar: cal, start: start, extra: ["series": .bool(true)])
            calendar.edits[id] = edit
            return id
        }
    }

    @Test(.scenario) func anEventWrittenFromStartToSave() async throws {
        let fixture = try await CalendarFixture.make()
        defer { fixture.world.close() }

        try await step("a new event starts at the next half hour, 15 minutes, in the default calendar, in the phone's zone") {
            let model = await editor(fixture)
            let work = try await fixture.calendar("Work")
            #expect(model.calendar == work)
            #expect(model.start == fixture.at(day: 10, 10, 30) && model.end == fixture.at(day: 10, 11))
            #expect(model.details.reminder == 15 && model.zone == stockholm && model.rule == nil)
            #expect(!model.isAllDay && model.canSave)
            #expect(await editor(fixture, day: fixture.at(day: 14, 0)).start == fixture.at(day: 14, 10, 30))
            #expect(await editor(fixture, now: { fixture.at(day: 10, 23, 40) }).start == fixture.at(day: 11, 0))
        }
        try await step("it is thirty minutes in the calendar of the account in view, or from the slot tapped") {
            let inbox = await fixture.world.mail.folder(fixture.home, .inbox)
            fixture.app.scope = .folder(inbox)
            let model = await editor(fixture, now: { fixture.at(day: 10, 10, 47) })
            let family = try await fixture.calendar("Family")
            #expect(model.calendar == family)
            #expect(model.start == fixture.at(day: 10, 11) && model.end == fixture.at(day: 10, 11, 30))
            let tapped = await editor(fixture, start: fixture.at(day: 14, 9, 30))
            #expect(tapped.start == fixture.at(day: 14, 9, 30) && tapped.end == fixture.at(day: 14, 10))
            fixture.app.scope = .allAccounts
            let everyone = await editor(fixture)
            #expect(everyone.calendar == (try await fixture.calendar("Work")))
        }
        try await step("only the calendars the owner can write to are offered") {
            let anna = fixture.anna
            await fixture.change { $0.addCalendar("Holidays", account: anna, readOnly: true) }
            await fixture.change { $0.addCalendar("Published", account: nil) }
            let model = await editor(fixture)
            #expect(model.writableCalendars.map { $0.calendars.map(\.name) } == [["Home", "Work"], ["Family"]])
            #expect(model.writableCalendars.map(\.account.email) == ["anna@example.org", "home@example.org"])
        }
        try await step("calendars that cannot be read say so, and read again the editor opens") {
            await fixture.world.mail.fail("calendar.list")
            #expect(await editor(fixture).loadFailed)
            await fixture.world.mail.succeed("calendar.list")
            #expect(await !editor(fixture).loadFailed)
        }
        try await step("a new event is saved as typed, and shows in the calendar as the engine holds it") {
            let model = await editor(fixture, start: fixture.at(day: 12, 14))
            model.details.title = "  Dentist "
            model.details.place = "Main street 4"
            model.durationMinutes = 45
            let id = try await model.save(scope: .event)
            let sent = try await saved(fixture)
            let work = try await fixture.calendar("Work")
            #expect(sent["id"] == nil && sent["calendar"] == work)
            #expect(sent["title"] == "Dentist" && sent["place"] == "Main street 4")
            #expect(sent["start"] == "2026-11-12T14:00:00[Europe/Stockholm]" && sent["end"] == "2026-11-12T14:45:00[Europe/Stockholm]")
            #expect(sent["reminder"] == "15" && sent["rule"] == nil && sent["rule_parts"] == nil && sent["guests"] == nil)
            let calendar = await fixture.model()
            #expect(calendar.days.first { $0.day == stockholmTime(day: 12, 0) }?.timed.map(\.event.id) == [id])
        }
        try await step("show as and private are saved, the length moves the end and the start keeps it") {
            let model = await editor(fixture)
            model.details.title = "Dentist"
            #expect(model.details.showAs == .busy && !model.details.isPrivate)
            model.details.showAs = .away
            model.details.isPrivate = true
            #expect(model.durationMinutes == EventEditorModel.defaultMinutes)
            model.durationMinutes = 90
            #expect(model.end.timeIntervalSince(model.start) == 90 * 60)
            model.start = model.start.addingTimeInterval(3_600)
            #expect(model.durationMinutes == 90)
            _ = try await model.save(scope: .event)
            let sent = try await saved(fixture)
            #expect(sent["show_as"] == "away" && sent["private"] == "yes")
        }
        try await step("an end before the start cannot be saved, and a lengths out of range is clamped") {
            let model = await editor(fixture)
            model.end = model.start.addingTimeInterval(-1_800)
            #expect(!model.canSave)
            await #expect(throws: EventEditError.endBeforeStart) { _ = try await model.save(scope: .event) }
            model.end = model.start.addingTimeInterval(1_800)
            model.start = fixture.at(day: 10, 15)
            #expect(model.end == fixture.at(day: 10, 15, 30) && model.canSave)
            #expect(EventEditorModel.lengthMinutes(.infinity) == EventEditorModel.maxMinutes)
            #expect(EventEditorModel.lengthMinutes(-.infinity) == 0 && EventEditorModel.lengthMinutes(.nan) == 0)
            #expect(EventEditorModel.lengthMinutes(1e300) == EventEditorModel.maxMinutes)
            #expect(EventEditorModel.lengthMinutes(-300) == 0 && EventEditorModel.lengthMinutes(5_400) == 90)
            model.details.end = .utc(Date(timeIntervalSinceReferenceDate: 1e300))
            #expect((0...EventEditorModel.maxMinutes).contains(model.durationMinutes))
        }
        try await step("all day has no reminder and ends on its last day, and off again gives the hours back") {
            let model = await editor(fixture, day: fixture.at(day: 14, 0))
            let (start, end) = (model.start, model.end)
            model.isAllDay = true
            #expect(model.details.reminder == nil)
            #expect(model.details.start == .date(year: 2026, month: 11, day: 14))
            #expect(model.details.end == .date(year: 2026, month: 11, day: 15))
            model.isAllDay = false
            #expect(model.start == start && model.end == end && model.details.reminder == 15)
            model.isAllDay = true
            _ = try await model.save(scope: .event)
            let sent = try await saved(fixture)
            #expect(sent["reminder"] == nil && sent["start"] == "2026-11-14" && sent["end"] == "2026-11-14")
        }
        try await step("an all-day event opens with its last day, runs 9 to 10 when made timed, and keeps its days when moved") {
            let id = try await fixture.allDay("Trip", day: 11, days: 2)
            let model = await editor(fixture, editing: whole(id))
            #expect(model.isAllDay && model.end == stockholmTime(day: 12, 0))
            model.isAllDay = false
            #expect(model.start == fixture.at(day: 11, 9) && model.end == fixture.at(day: 11, 10))
            #expect(model.pickerZone == model.zone)
            let moved = await editor(fixture, editing: whole(id))
            moved.start = stockholmTime(day: 20, 0)
            #expect(moved.end == stockholmTime(day: 21, 0) && moved.pickerZone == phoneCalendar().timeZone)
            _ = try await moved.save(scope: .event)
            #expect(try await saved(fixture)["end"] == "2026-11-21")
        }
        try await step("a timed event over several days becomes those days, and all day takes the day of the event's own zone") {
            let model = await editor(fixture)
            model.start = fixture.at(day: 10, 22)
            model.end = fixture.at(day: 12, 1)
            model.isAllDay = true
            #expect(model.details.start == .date(year: 2026, month: 11, day: 10))
            #expect(model.details.end == .date(year: 2026, month: 11, day: 13))
            #expect(model.end == stockholmTime(day: 12, 0), "the last day shown is the 12th")
            let cal = try await fixture.calendar("Work")
            let auckland = try #require(TimeZone(identifier: "Pacific/Auckland"))
            var there = phoneCalendar()
            there.timeZone = auckland
            let start = try #require(there.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 8)))
            let id = await fixture.change { calendar in
                let id = calendar.addEvent("Call", calendar: cal, start: start)
                calendar.edits[id] = [
                    "calendar": .string(cal), "title": .string("Call"), "start": .string("2026-11-11T08:00:00[Pacific/Auckland]"),
                    "end": .string("2026-11-11T09:00:00[Pacific/Auckland]"), "show_as": .string("busy")
                ]
                return id
            }
            let call = await editor(fixture, editing: whole(id))
            call.isAllDay = true
            #expect(call.details.start == .date(year: 2026, month: 11, day: 11))
            #expect(call.details.end == .date(year: 2026, month: 11, day: 12))
        }
        try await step("the day, the start and the end are picked from lists or typed, the length kept") {
            let model = await editor(fixture, start: fixture.at(day: 12, 16, 45))
            model.durationMinutes = 90
            model.startDay = fixture.at(day: 20, 0)
            #expect(model.start == fixture.at(day: 20, 16, 45) && model.end == fixture.at(day: 20, 18, 15))
            model.startDay = fixture.at(day: 12, 0)
            let choices = model.startMinuteChoices
            #expect(choices.first == 0 && choices.last == 23 * 60 + 30 && choices.contains(16 * 60 + 45))
            model.durationMinutes = 30
            model.startMinute = 9 * 60
            #expect(model.start == fixture.at(day: 12, 9) && model.end == fixture.at(day: 12, 9, 30))
            let lengths = model.endLengthChoices
            #expect(lengths.first == 0 && lengths.contains(30) && lengths.contains(60) && lengths == lengths.sorted())
            #expect(model.setStart(typed: "14.30") && model.start == fixture.at(day: 12, 14, 30))
            #expect(!model.setStart(typed: "25") && model.start == fixture.at(day: 12, 14, 30))
            #expect(model.setEnd(typed: "23:15") && model.end == fixture.at(day: 12, 23, 15))
            #expect(model.setEnd(typed: "1") && model.end == fixture.at(day: 13, 1), "after the start is the next day")
            #expect(!model.setEnd(typed: "soon") && model.end == fixture.at(day: 13, 1))
        }
        try await step("a new zone keeps the hours shown, and an event in a zone no IANA name matches is saved as UTC") {
            let model = await editor(fixture, start: fixture.at(day: 10, 11))
            model.zone = try #require(TimeZone(identifier: "America/New_York"))
            #expect(model.details.start
                == .zoned(DateComponents(year: 2026, month: 11, day: 10, hour: 11, minute: 0, second: 0), zone: "America/New_York"))
            #expect(model.start == fixture.at(day: 10, 17))
            _ = try await model.save(scope: .event)
            #expect(try await saved(fixture)["start"] == "2026-11-10T11:00:00[America/New_York]")
            let cal = try await fixture.calendar("Work")
            let instant = Date(timeIntervalSince1970: 1_795_146_180)  // 2026-11-20T03:43:00Z
            let id = await fixture.change { calendar in
                let id = calendar.addEvent("Odd zone", calendar: cal, start: instant)
                calendar.edits[id] = [
                    "calendar": .string(cal), "title": .string("Odd zone"), "start": .string("2026-11-20T03:43:00Z"),
                    "end": .string("2026-11-20T04:43:00Z"), "show_as": .string("busy")
                ]
                return id
            }
            let odd = await editor(fixture, editing: whole(id))
            #expect(odd.start == instant && odd.end == instant.addingTimeInterval(3_600))
            _ = try await odd.save(scope: .event)
            var sent = try await saved(fixture)
            #expect(sent["start"] == "2026-11-20T03:43:00Z" && sent["end"] == "2026-11-20T04:43:00Z")
            odd.start = instant.addingTimeInterval(3_600)
            _ = try await odd.save(scope: .event)
            sent = try await saved(fixture)
            #expect(sent["start"] == "2026-11-20T04:43:00Z")
        }
        try await step("the repeat presets: never, weekdays, weekly, and Custom is shown, never chosen") {
            let model = await editor(fixture)
            #expect(model.repeatChoice == .never)
            model.repeatChoice = .weekdays
            let rule = try #require(model.rule)
            #expect(rule.freq == .weekly && rule.interval == 1 && rule.byDay.map(\.weekday) == [1, 2, 3, 4, 5])
            #expect(model.repeatChoice == .weekdays)
            _ = try await model.save(scope: .event)
            #expect(try await savedRule(fixture) == RecurrenceRule(freq: .weekly, byDay: days(1, 2, 3, 4, 5)))
            let plain = await editor(fixture)
            plain.repeatChoice = .weekly
            #expect(plain.rule?.freq == .weekly)
            plain.repeatChoice = .everyTwoWeeks
            #expect(plain.rule?.interval == 2)
            plain.repeatChoice = .custom
            #expect(plain.repeatChoice == .everyTwoWeeks)
        }
        try await step("a custom repeat is sent in parts and opens again as it was made; opening Custom and backing out repeats nothing") {
            let model = await editor(fixture, start: stockholmTime(day: 10, 9))
            #expect(model.openCustom()?.frequency == .weekly && model.rule == nil)
            var custom = try #require(model.customRepeat)
            custom.frequency = .weekly
            custom.interval = 2
            custom.weekdays = [2, 4]
            custom.end = .after(5)
            model.customRepeat = custom
            let made = try #require(model.rule)
            let id = try await model.save(scope: .event)
            let opened = await editor(fixture, editing: whole(id))
            #expect(opened.rule == made && opened.customRepeat == custom && !opened.hasChanges)
            let backed = await editor(fixture)
            #expect(backed.openCustom() != nil && backed.repeatChoice == .never)
            _ = try await backed.save(scope: .event)
            #expect(try await saved(fixture)["rule_parts"] == nil)
        }
        try await step("a weekly repeat on days that do not hold the start moves the start to the first that does") {
            let friday = await editor(fixture, start: stockholmTime(day: 13, 10))
            let length = friday.end.timeIntervalSince(friday.start)
            var tuesday = try #require(friday.customRepeat)
            tuesday.frequency = .weekly
            tuesday.weekdays = [2]
            friday.customRepeat = tuesday
            #expect(friday.start == stockholmTime(day: 17, 10) && friday.end.timeIntervalSince(friday.start) == length)
            var both = tuesday
            both.weekdays = [2, 5]
            friday.start = stockholmTime(day: 13, 10)
            friday.customRepeat = both
            #expect(friday.start == stockholmTime(day: 13, 10))
            let toggled = await editor(fixture, start: stockholmTime(day: 13, 10))
            var pattern = try #require(toggled.customRepeat)
            pattern.frequency = .weekly
            pattern.weekdays = [2]
            toggled.customRepeat = pattern
            pattern.weekdays = [1]
            toggled.customRepeat = pattern
            #expect(toggled.start == stockholmTime(day: 16, 10), "counted from the start the owner chose")
            toggled.repeatChoice = .daily
            #expect(toggled.start == stockholmTime(day: 13, 10))
        }
        try await step("a series repeat ending on a date is editable, and an end on a day ends that day") {
            let id = try await series(fixture, day: 10, rule: RecurrenceRule(
                freq: .weekly, until: .utc(Cal.instant(2026, 11, 30, 22, 59, in: .gmt)), byDay: days(2)))
            let model = await editor(fixture, editing: whole(id))
            var custom = try #require(model.customRepeat)
            #expect(custom.frequency == .weekly && custom.interval == 1 && custom.weekdays == [2])
            guard case let .onDay(day) = custom.end else {
                Issue.record("an UNTIL rule ends on its date")
                return
            }
            #expect(phoneCalendar().isDate(day, inSameDayAs: fixture.at(day: 30, 12)))
            custom.end = .after(5)
            custom.interval = 2
            custom.weekdays = [2, 4]
            model.customRepeat = custom
            _ = try await model.save(scope: .event)
            #expect(try await savedRule(fixture) == RecurrenceRule(freq: .weekly, interval: 2, count: 5, byDay: days(2, 4)))
            let ending = await editor(fixture)
            var daily = try #require(ending.customRepeat)
            daily.frequency = .daily
            daily.end = .onDay(stockholmTime(day: 12, 0))
            ending.customRepeat = daily
            _ = try await ending.save(scope: .event)
            let rule = try #require(try await savedRule(fixture))
            let until = try #require(rule.until.flatMap { EventTime($0).instant(in: stockholm) })
            #expect(rule.freq == .daily && phoneCalendar().isDate(until, inSameDayAs: fixture.at(day: 12, 12)))
        }
        try await step("a monthly series repeats by date or by the weekday of the month, and follows a moved start") {
            let id = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .monthly))
            let model = await editor(fixture, editing: whole(id))
            var custom = try #require(model.customRepeat)
            #expect(custom.frequency == .monthly && custom.monthlyBy == .date)
            custom.monthlyBy = .weekday
            model.customRepeat = custom
            _ = try await model.save(scope: .event)
            #expect(try await savedRule(fixture) == RecurrenceRule(freq: .monthly, byDay: [WeekdayNum(weekday: 2, ordinal: 2)]))
            let byWeekday = try await series(fixture, day: 10, rule: RecurrenceRule(
                freq: .monthly, count: 6, byDay: [WeekdayNum(weekday: 2, ordinal: 2)]))
            let following = await editor(fixture, editing: whole(byWeekday))
            #expect(following.repeatChoice == .custom)
            following.start = fixture.at(day: 18, 9)
            #expect(following.customRepeat?.monthlyBy == .weekday)
            _ = try await following.save(scope: .event)
            #expect(try await savedRule(fixture)
                == RecurrenceRule(freq: .monthly, count: 6, byDay: [WeekdayNum(weekday: 3, ordinal: 3)]))
            let byDate = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .monthly, byMonthDay: [10]))
            let moved = await editor(fixture, editing: whole(byDate))
            moved.start = fixture.at(day: 12, 9)
            #expect(moved.repeatChoice == .monthly)
            _ = try await moved.save(scope: .event)
            #expect(try await saved(fixture)["start"] == "2026-11-12T09:00:00[Europe/Stockholm]")
            #expect(try await savedRule(fixture) == RecurrenceRule(freq: .monthly))
        }
        try await step("a weekly series moved to another day repeats on it") {
            let id = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .weekly, byDay: days(2)))
            let model = await editor(fixture, editing: whole(id))
            #expect(model.repeatChoice == .weekly)
            model.start = fixture.at(day: 11, 9)
            #expect(model.repeatChoice == .weekly)
            _ = try await model.save(scope: .event)
            #expect(try await savedRule(fixture) == RecurrenceRule(freq: .weekly))
        }
        try await step("a rule the picker does not show is Custom, and moving the series sends it as it came") {
            let rules = [
                RecurrenceRule(freq: .weekly, byDay: days(2, 4)), RecurrenceRule(freq: .weekly, byDay: days(2), bySecond: [30]),
                RecurrenceRule(freq: .monthly, byMonthDay: [10], rscale: "GREGORIAN"),
                RecurrenceRule(freq: .weekly, otherParts: ["X-OWN=kept"]), RecurrenceRule(freq: .hourly, interval: 4, count: 3),
                RecurrenceRule(freq: .weekly, weekStart: 7)
            ]
            for rule in rules {
                let id = try await series(fixture, day: 10, rule: rule)
                let model = await editor(fixture, editing: whole(id))
                #expect(model.repeatChoice == .custom, "\(rule)")
                model.start = fixture.at(day: 12, 9)
                #expect(model.repeatChoice == .custom, "\(rule)")
                _ = try await model.save(scope: .event)
                #expect(try await savedRule(fixture) == rule)
            }
            let hourly = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .hourly, interval: 4, count: 3))
            #expect(await editor(fixture, editing: whole(hourly)).customRepeat == nil, "the custom screen cannot show it")
        }
        try await step("a rule the editor cannot read is kept on a save that leaves the repeat alone, and Never takes it away") {
            let id = try await series(fixture, day: 10, rule: nil, text: "FREQ=MINUTELY;INTERVAL=30")
            let model = await editor(fixture, editing: whole(id))
            model.details.title = "Planning"
            _ = try await model.save(scope: .event)
            let kept = try await saved(fixture)
            #expect(kept["rule"] == "FREQ=MINUTELY;INTERVAL=30" && kept["rule_parts"] == nil)
            let again = await editor(fixture, editing: whole(id))
            again.repeatChoice = .weekly
            again.repeatChoice = .never
            _ = try await again.save(scope: .event)
            let taken = try await saved(fixture)
            #expect(taken["rule"] == nil && taken["rule_parts"] == nil)
        }
        try await step("a custom rule the calendar cannot hold blocks saving until the repeat is changed") {
            let family = try await fixture.calendar("Family")
            let hourly = RecurrenceRule(freq: .hourly, interval: 4, count: 3)
            await fixture.change { $0.unholdable[family] = [hourly] }
            let id = try await series(fixture, day: 10, rule: hourly)
            let model = await editor(fixture, editing: whole(id))
            #expect(!model.isOverLimits && model.canSave)
            model.calendar = family
            await model.checkRule()
            #expect(model.isOverLimits && !model.canSave)
            #expect(FakeCalendar.rule(try #require(await fixture.world.commands("calendar.rule_check").last?.params)["rule_parts"]) == hourly)
            model.repeatChoice = .weekly
            await model.checkRule()
            #expect(!model.isOverLimits && model.canSave)
        }
        try await step("one occurrence is edited alone by its token, and a series' times drop its exceptions after a warning") {
            let id = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .daily), exceptions: true)
            let one = await editor(
                fixture, editing: EventRequest(event: id, occurrence: "20261111T080000Z"),
                scope: .occurrence("20261111T080000Z"))
            #expect(await fixture.world.commands("calendar.edit").last?.params
                == ["id": id, "occurrence": "20261111T080000Z", "scope": "occurrence"])
            #expect(!one.editsRule)
            one.details.title = "Moved stand-up"
            _ = try await one.save(scope: one.scope)
            let sent = try await saved(fixture)
            #expect(sent["scope"] == "occurrence" && sent["occurrence"] == "20261111T080000Z" && sent["rule_parts"] == nil)
            let withExceptions = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .daily), exceptions: true)
            let all = await editor(fixture, editing: whole(withExceptions))
            all.details.title = "Planning"
            #expect(!all.dropsOverrides)
            all.start = fixture.at(day: 10, 10)
            #expect(all.dropsOverrides)
        }
        try await step("people typed become guests once each, and the organiser can be one of the calendar's extra addresses") {
            let work = try await fixture.calendar("Work")
            await fixture.change { calendar in
                for index in calendar.calendars.indices where calendar.calendars[index]["id"]?.string == work {
                    calendar.calendars[index]["organizers"] = .array([.string("info@example.org")])
                }
            }
            let model = await editor(fixture)
            model.details.title = "Planning"
            #expect(!model.offersOrganizer, "no guests, no one to send from")
            model.people = [
                Address(name: "Maja Ek", email: "maja.ek@example.org"), Address(name: nil, email: "MAJA.EK@example.org"),
                Address(name: nil, email: "nils@example.org")
            ]
            #expect(model.offersOrganizer && model.organizers == ["info@example.org"])
            model.organizer = "info@example.org"
            _ = try await model.save(scope: .event)
            let sent = try await saved(fixture)
            #expect(sent["guests"] == "Maja Ek <maja.ek@example.org>, nils@example.org" && sent["from"] == "info@example.org")
            let moved = await editor(fixture)
            moved.details.title = "Family"
            moved.people = [Address(name: nil, email: "nils@example.org")]
            moved.organizer = "info@example.org"
            moved.calendar = try await fixture.calendar("Family")
            #expect(moved.organizers.isEmpty && !moved.offersOrganizer)
            _ = try await moved.save(scope: .event)
            #expect(try await saved(fixture)["from"] == nil)
        }
        try await step("suggestions are the people the engine knows, never one already invited, read for the calendar's account") {
            await fixture.change {
                $0.people = [MailAddress(name: "Maja Ek", email: "maja.ek@example.org"), MailAddress(email: "mats@example.org")]
            }
            let model = await editor(fixture)
            #expect(model.suggestions(for: "ma").map(\.email) == ["maja.ek@example.org", "mats@example.org"])
            model.people = [Address(name: nil, email: "mats@example.org")]
            #expect(model.suggestions(for: "ma").map(\.email) == ["maja.ek@example.org"])
            #expect(model.suggestions(for: "ek").map(\.email) == ["maja.ek@example.org"])
            model.calendar = try await fixture.calendar("Family")
            await model.knownRead?.value
            #expect(await fixture.world.commands("mail.people").last?.params["account"] == fixture.home)
        }
        try await step("the invited open as people but the organiser, and every guest taken off is an empty list") {
            let id = try await fixture.timed("Planning", day: 10, 9)
            await fixture.change {
                $0.change(id, [
                    "organizer": .object(["email": .string("anna@example.org")]),
                    "attendees": .array([
                        .object(["email": .string("anna@example.org"), "response": .string("accepted")]),
                        .object(["name": .string("Maja Ek"), "email": .string("maja.ek@example.org")])
                    ])
                ])
            }
            let model = await editor(fixture, editing: whole(id))
            #expect(model.people.map(\.email) == ["maja.ek@example.org"] && !model.hasChanges)
            model.people = []
            _ = try await model.save(scope: .event)
            #expect(try await saved(fixture)["guests"] == "")
        }
        try await step("a meeting with more guests than listed keeps them all: a change goes as who was invited and taken off") {
            let id = try await fixture.timed("All hands", day: 10, 9)
            let cal = try await fixture.calendar("Work")
            let shown = (0..<100).map { JSONValue.object(["email": .string("g\($0)@example.org")]) }
            let edit: [String: JSONValue] = [
                "calendar": .string(cal), "title": .string("All hands"), "start": .string("2026-11-10T09:00:00[Europe/Stockholm]"),
                "end": .string("2026-11-10T10:00:00[Europe/Stockholm]"), "show_as": .string("busy"),
                "organizer": .object(["email": .string("anna@example.org")]), "attendees": .array(shown),
                "attendees_more": .number(50)
            ]
            await fixture.change { $0.edits[id] = edit }
            let model = await editor(fixture, editing: whole(id))
            #expect(model.people.count == 100 && model.morePeople == 50)
            model.details.title = "All hands, moved"
            _ = try await model.save(scope: .event)
            let untouched = try await saved(fixture)
            #expect(untouched["guests"] == nil && untouched["invite"] == nil && untouched["uninvite"] == nil)
            await fixture.change { $0.edits[id] = edit }
            let changing = await editor(fixture, editing: whole(id))
            changing.people.removeAll { $0.email == "g3@example.org" }
            changing.people.append(Address(name: "Ny", email: "ny@example.org"))
            _ = try await changing.save(scope: .event)
            let changed = try await saved(fixture)
            #expect(changed["guests"] == nil && changed["invite"] == "Ny <ny@example.org>" && changed["uninvite"] == "g3@example.org")
        }
        try await step("a save while the first runs makes no second, and a changed form is saved after the first") {
            let model = await editor(fixture)
            model.details.title = "Lunch"
            let before = await fixture.world.mail.calendar.saves.count
            await fixture.world.mail.hold("calendar.save")
            let first = Task { try? await model.save(scope: .event) }
            try await waitUntil("the first save under way") { model.isSaving }
            #expect(!model.canSave)
            let second = Task { try? await model.save(scope: .event) }
            await fixture.world.mail.release("calendar.save")
            let id = await first.value
            let again = await second.value
            #expect(id != nil && again == id && !model.isSaving)
            let afterFirst = await fixture.world.mail.calendar.saves.count
            #expect(afterFirst == before + 1)
            let changed = await editor(fixture)
            changed.details.title = "Lunch"
            await fixture.world.mail.hold("calendar.save")
            let one = Task { try? await changed.save(scope: .event) }
            try await fixture.world.mail.whenHeld("calendar.save")
            changed.details.title = "Dinner"
            let two = Task { try? await changed.save(scope: .event) }
            await fixture.world.mail.release("calendar.save")
            let made = await one.value
            let remade = await two.value
            #expect(made != nil && remade == made)
            let saves = await fixture.world.mail.calendar.saves
            #expect(saves.count == before + 3 && saves.last?["id"] == made && saves.last?["title"] == "Dinner")
        }
        try await step("a refused save says so, and a new event's save the engine did not answer is not made again") {
            await fixture.change { $0.failing["calendar.save"] = "not_editable" }
            let refused = await editor(fixture)
            await #expect(throws: EventEditError.store) { _ = try await refused.save(scope: .event) }
            await fixture.change { $0.failing["calendar.save"] = nil }
            let before = await fixture.world.mail.calendar.saves.count
            let model = await editor(fixture)
            model.details.title = "Lunch"
            await fixture.world.mail.fail("calendar.save", code: "not_answered")
            await #expect(throws: EventEditError.store) { _ = try await model.save(scope: .event) }
            await fixture.world.mail.succeed("calendar.save")
            await #expect(throws: EventEditError.store) { _ = try await model.save(scope: .event) }
            #expect(await fixture.world.mail.calendar.saves.count == before)
        }
        try await step("a new event is never offered a calendar of an account this build cannot sync") {
            await fixture.world.mail.changeAccounts { [home = fixture.home] in $0.change(home) { $0.provider = "gone" } }
            await fixture.app.reloadEngineAccounts()
            let model = await editor(fixture)
            #expect(model.writableCalendars.map(\.account.email) == ["anna@example.org"])
        }
    }

    /// A new event's save cut off by the engine closing: one that had gone may have made the event,
    /// one that had not is a plain failure. Each needs its own engine, which the close ends.
    @Test(.scenario) func aSaveCutOffByTheEngineClosing() async throws {
        let after = try await CalendarFixture.make()
        defer { after.world.close() }
        try await step("closed after the save went, the event may have been made and is not made again") {
            let model = await editor(after)
            model.details.title = "Lunch"
            await after.world.mail.hold("calendar.save")
            let saving = Task { try? await model.save(scope: .event) }
            try await after.world.mail.whenHeld("calendar.save")
            await after.world.engine.close()
            #expect(await saving.value == nil)
            await after.world.mail.release("calendar.save")
            #expect(model.madeUnconfirmed)
        }
        let before = try await CalendarFixture.make()
        defer { before.world.close() }
        try await step("closed before it went, it is a plain failure") {
            let model = await editor(before)
            model.details.title = "Lunch"
            await before.world.engine.close()
            try await waitUntil("the engine lost") { before.world.app.engineStatus == .gone }
            before.world.app.engineStatus = .ready
            await #expect(throws: EventEditError.store) { _ = try await model.save(scope: .event) }
            #expect(!model.madeUnconfirmed)
        }
    }
}
