// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// What the calendar decides without an engine: the instant a time names, the links in an event,
/// the repeat presets and the custom pattern, typed times, the answer dialog's choices, the
/// proposal sheet, and the Mac's quick event handing its work to the editor. Synthetic input only.
@MainActor @Suite struct CalendarValuesScenarioTests {
    private let phone = phoneCalendar()
    /// Tuesday 10 November 2026 at 9, the second Tuesday of the month.
    private var start: Date { stockholmTime(day: 10, 9) }

    @Test(.scenario) func timesLinksAndPatterns() async throws {
        try await step("a time in a zone is placed in that zone, a gap moves forward, a repeated hour takes the first") {
            let berlin = EventTime.zoned(Cal.wall(2026, 7, 1, 9), zone: "Europe/Berlin")
            #expect(berlin.instant(in: .gmt) == Cal.instant(2026, 7, 1, 7, in: .gmt))
            let unknown = EventTime.zoned(Cal.wall(2026, 7, 1, 9), zone: "Nowhere/Atlantis")
            #expect(unknown.instant(in: Cal.stockholm) == Cal.instant(2026, 7, 1, 9))
            let gap = EventTime.zoned(Cal.wall(2026, 3, 29, 2, 30), zone: "Europe/Stockholm")
            #expect(gap.instant(in: .gmt) == Cal.instant(2026, 3, 29, 1, 30, in: .gmt))
            let repeated = EventTime.zoned(Cal.wall(2026, 10, 25, 2, 30), zone: "Europe/Stockholm")
            #expect(repeated.instant(in: .gmt) == Cal.instant(2026, 10, 25, 0, 30, in: .gmt))
        }
        try await step("a day that is no date, or a year out of range, names no instant; early years are proleptic Gregorian") {
            #expect(EventTime.date(year: 2026, month: 2, day: 30).instant(in: .gmt) == nil)
            #expect(EventTime.floating(Cal.wall(10_000, 1, 1, 9)).instant(in: .gmt) == nil)
            #expect(EventTime.date(year: 2028, month: 2, day: 29).instant(in: .gmt) != nil)
            let early = Date(timeIntervalSince1970: -14_826_639_600)  // 1500-03-01 09:00 UTC, proleptic
            #expect(EventTime.floating(Cal.wall(1500, 3, 1, 9)).instant(in: .gmt) == early)
            #expect(EditorTimes.wall(.utc(early)) == Cal.wall(1500, 3, 1, 9))
            #expect(EventEditorModel.time(.day(year: 1500, month: 2, day: 28), allDayEnd: true)
                == .date(year: 1500, month: 3, day: 1))
        }
        try await step("wall times are counted apart, and a time made like another keeps its kind") {
            let from = EventTime.zoned(Cal.wall(2026, 3, 29, 1), zone: "Europe/Stockholm")
            let to = EventTime.zoned(Cal.wall(2026, 3, 29, 4), zone: "Europe/Stockholm")
            #expect(EditorTimes.distance(from: from, to: to) == 3 * 3_600, "wall time, though only two hours pass")
            #expect(EditorTimes.distance(from: .date(year: 2026, month: 3, day: 1), to: .date(year: 2026, month: 3, day: 2)) == 86_400)
            #expect(EditorTimes.distance(from: .floating(DateComponents(year: 300_000_000)), to: to) == nil)
            #expect(EditorTimes.make(like: .utc(.distantPast), at: stockholmTime(day: 10, 9), phone: phone) == .utc(stockholmTime(day: 10, 9)))
        }
        try await step("typed times are read in the owner's language, and what is no time is refused") {
            let read: [(String, Int)] = [
                ("9", 540), ("09", 540), ("930", 570), ("0930", 570), ("16:45", 1005), ("16.45", 1005),
                ("4:45 pm", 1005), ("4pm", 960), ("12 am", 0), ("12:30 PM", 750), (" 7:05 ", 425), ("0", 0),
                ("9:30 a.m.", 570), ("4:45 p.m.", 1005)
            ]
            for (text, minutes) in read { #expect(EventEditorModel.minuteOfDay(typed: text) == minutes, "\(text)") }
            for text in ["", "24", "9:60", "13 pm", "0 am", "abc", "12345", "9::30", "-1", "9:3"] {
                #expect(EventEditorModel.minuteOfDay(typed: text) == nil, "\(text)")
            }
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
            for locale in ["en_US", "sv_SE", "ko_KR", "ar_EG", "hi_IN"] {
                for minute in [0, 9 * 60 + 30, 16 * 60 + 45, 23 * 60 + 59] {
                    var style = Date.FormatStyle(date: .omitted, time: .shortened)
                    style.timeZone = utc.timeZone
                    style.locale = Locale(identifier: locale)
                    let shown = Date(timeIntervalSince1970: Double(minute) * 60).formatted(style)
                    #expect(EventEditorModel.minuteOfDay(typed: shown, locale: Locale(identifier: locale)) == minute, "\(shown)")
                }
            }
        }
        try await step("links: web links only, each once, at most the limit, and the meeting service is the one that joins") {
            let found = EventLinks.find(in: "Video call: https://meet.example.org/j/123?pwd=abc\nDial in +46 8 555 010 20")
            #expect(found.map(\.absoluteString) == ["https://meet.example.org/j/123?pwd=abc"])
            let others = "javascript:alert(1) file:///etc/passwd tel:+46855501020 mailto:bo@example.org ftp://example.org/x"
            #expect(EventLinks.find(in: others).isEmpty)
            let many = (0..<8).map { "https://example.org/\($0 % 5)" }.joined(separator: " ")
            let limited = EventLinks.find(in: many, limit: 3)
            #expect(limited.count == 3 && Set(limited).count == 3)
            func meeting(_ text: String) -> String? { EventLinks.meeting(in: [URL(string: text)].compactMap { $0 })?.absoluteString }
            for yes in ["https://us02web.zoom.us/j/123", "https://meet.google.com/abc", "https://teams.live.com/meet/1", "https://meet.jit.si/R"] {
                #expect(meeting(yes) != nil, "\(yes)")
            }
            for no in ["https://evilzoom.us/j/123", "https://zoom.us.example.org/j/123", "http://us02web.zoom.us/j/123",
                       "https://video.attacker.example/rooms/join/42", "https://example.org/agenda"] {
                #expect(meeting(no) == nil, "\(no)")
            }
            let own = try #require(URL(string: "https://video.example.org/room/7"))
            let zoom = try #require(URL(string: "https://zoom.us/j/123"))
            #expect(EventLinks.meeting(join: own, in: [zoom]) == own && EventLinks.meeting(join: nil, in: [zoom]) == zoom)
            #expect(EventLinks.meeting(join: URL(string: "http://video.example.org/x"), in: []) == nil)
            #expect(EventLinks.isMeetingService(zoom) && !EventLinks.isMeetingService(own))
        }
        try await step("Join shows from a quarter before the start until the end, and the place opens Maps with its whole text") {
            let begin = Date(timeIntervalSince1970: 1_800_000_000)
            var occurrence = CalendarEventRow(
                id: "e1", calendar: "k1", start: begin, end: begin.addingTimeInterval(1_800), title: "Call")
            occurrence.notes = "https://meet.google.com/abc-defg-hij"
            #expect(EventLinks.joinable(occurrence, now: begin.addingTimeInterval(-16 * 60)) == nil)
            #expect(EventLinks.joinable(occurrence, now: begin.addingTimeInterval(-15 * 60)) != nil)
            #expect(EventLinks.joinable(occurrence, now: begin.addingTimeInterval(1_799)) != nil)
            #expect(EventLinks.joinable(occurrence, now: begin.addingTimeInterval(1_800)) == nil)
            occurrence.notes = "https://example.org/agenda"
            occurrence.join = URL(string: "https://video.example.org/room/7")
            #expect(EventLinks.joinable(occurrence, now: begin) == occurrence.join)
            let url = try #require(EventLinks.maps(for: "Café Bo & Co, Drottninggatan 1#2"))
            let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            #expect(url.scheme == "maps" && query.map(\.name) == ["q"] && query.first?.value == "Café Bo & Co, Drottninggatan 1#2")
            #expect(EventLinks.maps(for: "  ") == nil && EventLinks.maps(for: "https://teams.microsoft.com/l/meetup-join/x") == nil)
        }
        try await step("each preset is the choice of its own rule, a rule on the start's day is still the preset, a longer rule is Custom") {
            for choice in RepeatChoice.offered { #expect(RepeatChoice.of(choice.rule, start: start, phone: phone) == choice) }
            #expect(RepeatChoice.custom.rule == nil && RepeatChoice.never.rule == nil)
            #expect(RepeatChoice.of(.init(freq: .weekly, byDay: [.init(weekday: 2)]), start: start, phone: phone) == .weekly)
            #expect(RepeatChoice.of(.init(freq: .weekly, interval: 2, byDay: [.init(weekday: 2)]), start: start, phone: phone) == .everyTwoWeeks)
            #expect(RepeatChoice.of(.init(freq: .monthly, byMonthDay: [10]), start: start, phone: phone) == .monthly)
            #expect(RepeatChoice.of(.init(freq: .yearly, byMonthDay: [10], byMonth: [11]), start: start, phone: phone) == .yearly)
            let custom: [RecurrenceRule] = [
                .init(freq: .daily, count: 5), .init(freq: .daily, until: .day(year: 2026, month: 12, day: 1)),
                .init(freq: .daily, interval: 3), .init(freq: .weekly, byDay: [.init(weekday: 3)]),
                .init(freq: .weekly, byDay: [.init(weekday: 2), .init(weekday: 4)]), .init(freq: .monthly, byMonthDay: [11]),
                .init(freq: .monthly, byDay: [.init(weekday: 2, ordinal: 2)]), .init(freq: .yearly, byMonth: [12]),
                .init(freq: .hourly), .init(freq: .daily, byHour: [9]), .init(freq: .daily, weekStart: 7),
                .init(freq: .daily, otherParts: ["X-NAME=1"])
            ]
            for rule in custom { #expect(RepeatChoice.of(rule, start: start, phone: phone) == .custom, "\(rule)") }
            #expect(RepeatChoice.of(nil, start: start, phone: phone) == .never)
        }
        try await step("a new pattern is weekly on the start's weekday, and the fifth weekday repeats on the last") {
            let pattern = CustomRepeat(start: start, phone: phone)
            #expect(pattern.frequency == .weekly && pattern.interval == 1 && pattern.weekdays == [2] && pattern.end == .never)
            #expect([1, 7, 8, 14, 15, 21, 22, 28, 29, 31].map(CustomRepeat.ordinal(day:)) == [1, 1, 2, 2, 3, 3, 4, 4, -1, -1])
            let late = phone.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 9)) ?? .distantPast
            var monthly = CustomRepeat(start: late, phone: phone)
            monthly.frequency = .monthly
            monthly.monthlyBy = .weekday
            let rule = monthly.rule(startTime: .utc(late), start: late, phone: phone)
            #expect(rule.byDay == [.init(weekday: 2, ordinal: -1)])
            #expect(CustomRepeat(rule: rule, start: late, phone: phone)?.monthlyBy == .weekday)
        }
        try await step("rules the screen shows come back as the same rule, and rules it cannot show are no pattern") {
            let zoned = EventTime.zoned(Cal.wall(2026, 11, 10, 9), zone: "Europe/Stockholm")
            let shown: [RecurrenceRule] = [
                .init(freq: .daily, interval: 3), .init(freq: .weekly, interval: 2, byDay: [.init(weekday: 2), .init(weekday: 4)]),
                .init(freq: .monthly), .init(freq: .monthly, byDay: [.init(weekday: 2, ordinal: 2)]), .init(freq: .yearly, count: 4)
            ]
            for rule in shown {
                let pattern = try #require(CustomRepeat(rule: rule, start: start, phone: phone), "\(rule)")
                #expect(pattern.rule(startTime: zoned, start: start, phone: phone) == rule)
            }
            let bySetPos = try #require(CustomRepeat(
                rule: .init(freq: .monthly, byDay: [.init(weekday: 2)], bySetPos: [2]), start: start, phone: phone))
            #expect(bySetPos.monthlyBy == .weekday)
            let empty = try #require(CustomRepeat(rule: .init(freq: .weekly), start: start, phone: phone))
            #expect(empty.weekdays == [2])
            var none = empty
            none.weekdays = []
            #expect(none.rule(startTime: .floating(Cal.wall(2026, 11, 10, 9)), start: start, phone: phone).byDay == [.init(weekday: 2)])
            let unshown: [RecurrenceRule] = [
                .init(freq: .hourly), .init(freq: .daily, byDay: [.init(weekday: 1)]), .init(freq: .weekly, byDay: [.init(weekday: 2, ordinal: 1)]),
                .init(freq: .monthly, byMonthDay: [12]), .init(freq: .monthly, byDay: [.init(weekday: 3, ordinal: 2)]),
                .init(freq: .monthly, byDay: [.init(weekday: 2), .init(weekday: 4)]), .init(freq: .yearly, byMonth: [10]),
                .init(freq: .daily, byYearDay: [100]), .init(freq: .daily, weekStart: 7), .init(freq: .daily, skip: .forward)
            ]
            for rule in unshown { #expect(CustomRepeat(rule: rule, start: start, phone: phone) == nil, "\(rule)") }
        }
        try await step("an end after a count stays within its bounds, and an end on a day is written as the start's kind of time") {
            var pattern = CustomRepeat(start: start, phone: phone)
            pattern.end = .after(5000)
            #expect(pattern.rule(startTime: .utc(start), start: start, phone: phone).count == CustomRepeat.counts.upperBound)
            pattern.end = .after(0)
            #expect(pattern.rule(startTime: .utc(start), start: start, phone: phone).count == CustomRepeat.counts.lowerBound)
            let last = stockholmTime(day: 20, 14)
            pattern.end = .onDay(last)
            #expect(pattern.rule(startTime: .date(year: 2026, month: 11, day: 10), start: start, phone: phone).until
                == .day(year: 2026, month: 11, day: 20))
            #expect(pattern.rule(startTime: .floating(Cal.wall(2026, 11, 10, 9)), start: start, phone: phone).until
                == .floating(Cal.wall(2026, 11, 20, 23, 59)))
            let zoned = pattern.rule(startTime: .zoned(Cal.wall(2026, 11, 10, 9), zone: "Europe/Stockholm"), start: start, phone: phone)
            #expect(zoned.until == .utc(stockholmTime(day: 21, 0).addingTimeInterval(-1)))
            let read = try #require(CustomRepeat(rule: zoned, start: start, phone: phone))
            if case let .onDay(day) = read.end { #expect(phone.isDate(day, inSameDayAs: last)) } else { Issue.record("no end day") }
        }
        try await step("the answer dialog offers each open question's answers, and an answer goes at once with nothing to ask") {
            let one = EventScope.occurrence("20261110T090000Z")
            #expect(offered(one, true) == [["occurrence", "sends"], ["occurrence", "quiet"], ["series", "sends"], ["series", "quiet"]])
            #expect(offered(one, false) == [["occurrence", "sends"], ["series", "sends"]])
            #expect(offered(nil, true) == [["series", "sends"], ["series", "quiet"]] && offered(nil, false) == [["series", "sends"]])
            #expect(RSVPControl.answersAtOnce(occurrence: nil, canWithholdReply: false, canComment: false))
            #expect(!RSVPControl.answersAtOnce(occurrence: one, canWithholdReply: false, canComment: false))
            #expect(!RSVPControl.answersAtOnce(occurrence: nil, canWithholdReply: true, canComment: false))
            #expect(!RSVPControl.answersAtOnce(occurrence: nil, canWithholdReply: false, canComment: true))
        }
        try await step("an unusual reminder is offered beside the usual ones, and a zone is found by its identifier with spaces") {
            #expect(EventEditorView.reminderChoices(current: 15) == EventEditorView.reminders)
            let odd = EventEditorView.reminderChoices(current: 45)
            #expect(odd.last == 45 && odd.count == EventEditorView.reminders.count + 1)
            #expect(ZonePicker.matching("").count == TimeZone.knownTimeZoneIdentifiers.count)
            #expect(ZonePicker.matching("  STOCKHOLM ").contains("Europe/Stockholm"))
            #expect(ZonePicker.matching("new york").contains("America/New_York"))
            #expect(!ZonePicker.matching("stockholm").contains("America/New_York"))
            #expect(ZonePicker.matching("no such place anywhere").isEmpty)
        }
        try await step("the proposal sheet starts from the meeting's times with Tentative, and sends only a time that ends after it starts") {
            func meeting(allDay: Bool) throws -> CalendarEventRow {
                let json = allDay
                    ? #"{"id":"e1","calendar":"k1","start":"2026-11-20","end":"2026-11-21","all_day":true}"#
                    : #"{"id":"e1","calendar":"k1","start":"2026-11-20T08:00:00Z","end":"2026-11-20T09:00:00Z"}"#
                return try JSONDecoder().decode(CalendarEventRow.self, from: Data(json.utf8))
            }
            var model = ProposeTimeModel(event: try meeting(allDay: false), scope: .occurrence("20261120T080000Z"), phone: phone)
            #expect(model.start == utcTime(2026, 11, 20, 8) && model.end == utcTime(2026, 11, 20, 9))
            #expect(model.answer == .tentative && model.note.isEmpty && model.canSend)
            model.end = model.start
            #expect(!model.canSend)
            model.end = model.start.addingTimeInterval(60)
            #expect(model.canSend)
            var days = ProposeTimeModel(event: try meeting(allDay: true), scope: .event, phone: phone)
            #expect(days.allDay && days.canSend)
            let sent = days.sentTimes(phone: phone)
            #expect(EventProposal.wire(sent.start, allDay: true) == "2026-11-20" && EventProposal.wire(sent.end, allDay: true) == "2026-11-21")
            days.end = days.start
            #expect(days.canSend, "one day is a day's proposal")
            days.end = days.start.addingTimeInterval(-86_400)
            #expect(!days.canSend)
        }
    }

    @Test(.scenario) func theQuickEventAndTheEditorShareTheOwnersWork() async throws {
        let app = AppModel()
        try await step("a slot clicked opens the quick event there, and a reminder tapped waits for it") {
            let slot = stockholmTime(day: 12, 16, 30)
            app.showQuickEvent(start: slot)
            #expect(app.quickEvent?.start == slot && app.eventEditor == nil && app.holdsWork)
            app.showEvent(EventRequest(event: "e1", occurrence: nil))
            #expect(app.eventToShow == nil)
            app.closeQuickEvent()
            #expect(app.quickEvent == nil && app.eventToShow?.event == "e1")
            app.eventToShow = nil
        }
        try await step("More options carries what is typed into the editor, and quit asks about it until it closes") {
            _ = try opened(app, title: "Dentist")
            #expect(app.unsavedEditorCount == 1)
            app.closeQuickEvent()
            #expect(app.unsavedEditorCount == 0)
            let draft = try opened(app, title: "Dentist")
            app.moreOptions(draft)
            #expect(app.quickEvent == nil && app.eventEditor?.draft === draft)
            #expect(app.eventEditor?.draft?.details.title == "Dentist")
            app.eventEditor = nil
        }
        try await step("another slot clicked keeps a quick event with work in it and replaces an empty one") {
            let draft = try opened(app, title: "Dentist")
            app.showQuickEvent(start: stockholmTime(day: 14, 9))
            #expect(app.quickEvent?.draft === draft)
            app.closeQuickEvent()
            let empty = try opened(app)
            app.showQuickEvent(start: stockholmTime(day: 14, 9))
            #expect(app.quickEvent?.draft !== empty && app.quickEvent?.start == stockholmTime(day: 14, 9))
            #expect(app.unsavedEditorCount == 0)
            app.closeQuickEvent()
        }
        try await step("an address being typed is work, and a quick event left behind goes to the editor or closes") {
            let draft = try opened(app)
            draft.typing = "bo@exa"
            #expect(draft.hasChanges)
            app.quickEventLeftView()
            #expect(app.quickEvent == nil && app.eventEditor?.draft === draft)
            app.eventEditor = nil
            _ = try opened(app)
            app.quickEventLeftView()
            #expect(app.quickEvent == nil && app.eventEditor == nil)
        }
        try await step("New event over a quick event is one editor, and a waiting editor opens after the quick event") {
            let draft = try opened(app, title: "Dentist")
            app.showNewEvent()
            #expect(app.quickEvent == nil && app.eventEditor?.draft === draft)
            app.eventEditor = nil
            _ = try opened(app)
            app.showNewEvent()
            #expect(app.quickEvent == nil && app.eventEditor != nil && app.eventEditor?.draft == nil)
            app.eventEditor = nil
            _ = try opened(app)
            app.pendingEventEditor = EventEditorRequest(editing: EventRequest(event: "e1", occurrence: nil))
            app.openPending()
            #expect(app.eventEditor == nil)
            app.closeQuickEvent()
            #expect(app.eventEditor?.editing?.event == "e1")
            app.eventEditor = nil
        }
        try await step("a reminder tapped waits for the editor, an edit from the details opens once they close, quit closes the quick event") {
            app.showNewEvent(day: stockholmTime(day: 12, 0))
            #expect(app.eventEditor?.day == stockholmTime(day: 12, 0))
            let request = EventRequest(event: "e2", occurrence: nil)
            app.showEvent(request)
            #expect(app.eventToShow == nil, "the event being written stays")
            app.eventEditor = nil
            app.openPending()
            #expect(app.eventToShow == request)
            app.edit(request, scope: .event)
            #expect(app.eventToShow == nil && app.eventEditor == nil)
            app.openPending()
            #expect(app.eventEditor?.editing == request)
            app.eventEditor = nil
            app.showQuickEvent(start: stockholmTime(day: 12, 9))
            app.closeSheetsForQuit()
            #expect(app.quickEvent == nil)
        }
    }

    private func offered(_ occurrence: EventScope?, _ canWithhold: Bool) -> [[String]] {
        RSVPControl.choices(occurrence: occurrence, canWithholdReply: canWithhold).map {
            [$0.scope == .event ? "series" : "occurrence", $0.sends ? "sends" : "quiet"]
        }
    }

    private func opened(_ app: AppModel, title: String? = nil) throws -> EventEditorModel {
        app.showQuickEvent(start: stockholmTime(day: 12, 16, 30))
        let draft = try #require(app.quickEvent?.draft)
        if let title { draft.details.title = title }
        return draft
    }
}
