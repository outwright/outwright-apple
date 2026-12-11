// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

@Suite struct DaySectionsTests {
    private func row(_ id: Int64, _ date: Date) -> MailRow {
        MailRow(
            id: "m\(id)", thread: "t\(id)", account: "a", folder: "f1", date: date, from: MailAddress(email: "bo@example.org"))
    }

    @Test func groupsTodayYesterdayWeekdaysDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "sv_SE")
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        // Friday 6 November 2026, 15:00.
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 15)))
        func day(_ offset: Int, hour: Int = 9) throws -> Date {
            let start = try #require(calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)))
            return try #require(calendar.date(byAdding: .hour, value: hour, to: start))
        }
        let rows = [
            row(1, try day(0, hour: 14)), row(2, try day(0, hour: 8)), row(3, try day(-1)), row(4, try day(-3)),
            row(5, try day(-30)),
        ]
        let sections = DaySections.group(rows, now: now, calendar: calendar)
        #expect(sections.prefix(3).map(\.title) == ["I dag", "I går", "tisdag"])
        #expect(sections.count == 4)
        #expect(sections.map { $0.rows.map(\.id) } == [["m1", "m2"], ["m3"], ["m4"], ["m5"]])
    }

    /// Rows taken out and put in change only their days, and come to what grouping the whole list
    /// would give.
    @Test func changedRowsRegroupOnlyTheirDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 15)))
        var rows = (0..<40).map { row(Int64($0), now.addingTimeInterval(-Double($0) * 6 * 3_600 - 1_800)) }
        var grouping = DayGrouping()
        grouping.regroup(Self.sorted(rows), now: now, calendar: calendar)
        let untouched = grouping.sections
        // Out: every seventh row, and every row of the fifth day back, so that day empties.
        let emptied = try #require(calendar.date(byAdding: .day, value: -5, to: calendar.startOfDay(for: now)))
        let removedRows = rows.enumerated()
            .filter { $0.offset % 7 == 3 || calendar.startOfDay(for: $0.element.date) == emptied }.map(\.element)
        // In: rows on days already shown and on days past the oldest, across the end of summer time.
        let added = [1, 30, 75, 200, 250, 270, 285].enumerated().map { index, hours in
            row(Int64(40 + index), now.addingTimeInterval(-Double(hours) * 3_600))
        }
        let out = Set(removedRows.map(\.id))
        rows.removeAll { out.contains($0.id) }
        rows += added
        grouping.apply(removing: removedRows, inserting: added, now: now, calendar: calendar)
        #expect(grouping.sections == DaySections.group(Self.sorted(rows), now: now, calendar: calendar))
        #expect(!grouping.sections.contains { $0.id == emptied })
        // A day nothing changed in is the same value as before.
        let changedDays = Set((removedRows + added).map { calendar.startOfDay(for: $0.date) })
        #expect(untouched.contains { !changedDays.contains($0.id) })
        for section in untouched where !changedDays.contains(section.id) {
            #expect(grouping.sections.first { $0.id == section.id } == section)
        }
    }

    /// Every row carries the label it shows, worked out as the rows are grouped (and as they change),
    /// so a list that is drawn asks for none.
    @Test func everyRowCarriesItsLabel() throws {
        let calendar = try swedish()
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 3, hour: 15)))
        let rows = Self.sorted(stride(from: -24 * 400, through: 12, by: 7).enumerated().map { index, hours in
            row(Int64(index), now.addingTimeInterval(Double(hours) * 3_600))
        })
        var grouping = DayGrouping()
        grouping.regroup(Array(rows.prefix(200)), now: now, calendar: calendar)
        grouping.apply(removing: [], inserting: Array(rows.dropFirst(200)), now: now, calendar: calendar)
        for section in grouping.sections {
            #expect(section.labels.count == section.rows.count)
            for row in section.rows {
                #expect(section.labels[row.id] == DaySections.rowLabel(row.date, now: now, calendar: calendar))
            }
        }
    }

    /// A new day, another time zone or another language: the labels are worked out again at the
    /// list's next change.
    @Test func theLabelsFollowTheDayAndTheZone() throws {
        let calendar = try swedish()
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 15)))
        let sent = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 9, minute: 20)))
        var grouping = DayGrouping()
        grouping.regroup([row(1, sent)], now: now, calendar: calendar)
        #expect(grouping.sections.first?.labels["m1"] == "09:20")
        let tomorrow = now.addingTimeInterval(86_400)
        grouping.apply(removing: [], inserting: [], now: tomorrow, calendar: calendar)
        #expect(grouping.sections.first?.labels["m1"] == DaySections.rowLabel(sent, now: tomorrow, calendar: calendar))
        #expect(grouping.sections.first?.labels["m1"] != "09:20")
        let london = try swedish("Europe/London")
        let sentToday = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 9, minute: 20)))
        grouping.regroup([row(2, sentToday)], now: tomorrow, calendar: calendar)
        #expect(grouping.isStale(now: tomorrow, calendar: london))
        grouping.apply(removing: [], inserting: [], now: tomorrow, calendar: london)
        #expect(grouping.sections.first?.labels["m2"] == "08:20")
    }

    private static func sorted(_ rows: [MailRow]) -> [MailRow] {
        rows.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id > $1.id }
    }

    @Test func englishTitles() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 15)))
        let yesterday = now.addingTimeInterval(-86_400)
        let sections = DaySections.group([row(1, now), row(2, yesterday)], now: now, calendar: calendar)
        #expect(sections.map(\.title) == ["Today", "Yesterday"])
    }

    /// The reading header gives the time for older mail too, not only today's.
    @Test func readingLabelHasTimeForOlderMail() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "sv_SE")
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let sent = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 9, minute: 20)))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 15)))
        let label = DaySections.readingLabel(sent, now: now, calendar: calendar)
        #expect(label.contains("09:20"))
        #expect(label.contains("12"))
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 9, minute: 20)))
        #expect(DaySections.readingLabel(today, now: now, calendar: calendar) == "09:20")
    }

    // MARK: A list's row labels, known for the day

    private func swedish(_ zone: String = "Europe/Stockholm") throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "sv_SE")
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return calendar
    }

    /// Every label a list keeps for the day is the one worked out for the row: today, yesterday,
    /// the week, this year and earlier, asked twice.
    @Test func rowLabelsKeptAreTheOnesWorkedOut() throws {
        let calendar = try swedish()
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 3, hour: 15)))
        var labels = RowLabels()
        for hours in stride(from: -24 * 400, through: 12, by: 7) {
            let date = now.addingTimeInterval(Double(hours) * 3_600)
            let worked = DaySections.rowLabel(date, now: now, calendar: calendar)
            #expect(labels.label(date, now: now, calendar: calendar) == worked)
            #expect(labels.label(date, now: now, calendar: calendar) == worked)
        }
    }

    /// Past midnight a row of the day before says Yesterday, no longer its time.
    @Test func rowLabelsFollowTheDay() throws {
        let calendar = try swedish()
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 50)))
        let sent = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 9, minute: 20)))
        var labels = RowLabels()
        #expect(labels.label(sent, now: now, calendar: calendar) == "09:20")
        let after = now.addingTimeInterval(20 * 60)
        #expect(labels.label(sent, now: after, calendar: calendar) == DaySections.rowLabel(sent, now: after, calendar: calendar))
        #expect(labels.label(sent, now: after, calendar: calendar) != "09:20")
    }

    /// Another time zone or language gives the labels of that one.
    @Test func rowLabelsFollowTheTimeZoneAndLanguage() throws {
        let stockholm = try swedish()
        let now = try #require(stockholm.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 15)))
        let sent = try #require(stockholm.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 9, minute: 20)))
        var labels = RowLabels()
        #expect(labels.label(sent, now: now, calendar: stockholm) == "09:20")
        let london = try swedish("Europe/London")
        #expect(labels.label(sent, now: now, calendar: london) == "08:20")
        var english = stockholm
        english.locale = Locale(identifier: "en_US")
        let yesterday = sent.addingTimeInterval(-24 * 3_600)
        #expect(labels.label(yesterday, now: now, calendar: stockholm) == DaySections.rowLabel(yesterday, now: now, calendar: stockholm))
        #expect(labels.label(yesterday, now: now, calendar: english) == DaySections.rowLabel(yesterday, now: now, calendar: english))
        #expect(labels.label(yesterday, now: now, calendar: english) != labels.label(yesterday, now: now, calendar: stockholm))
    }

    /// Another calendar of the same time zone and language gives that calendar's labels.
    @Test func rowLabelsFollowTheCalendar() throws {
        let gregorian = try swedish()
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.locale = gregorian.locale
        buddhist.timeZone = gregorian.timeZone
        let now = try #require(gregorian.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 15)))
        let old = try #require(gregorian.date(from: DateComponents(year: 2024, month: 3, day: 2, hour: 9)))
        var labels = RowLabels()
        let first = labels.label(old, now: now, calendar: gregorian)
        #expect(first == DaySections.rowLabel(old, now: now, calendar: gregorian))
        let second = labels.label(old, now: now, calendar: buddhist)
        #expect(second == DaySections.rowLabel(old, now: now, calendar: buddhist))
        #expect(second != first)
    }

    /// 12- or 24-hour time chosen with the language: each gives its own times. (The system's own
    /// 24-hour setting changes no locale a test can make; its change drops the labels by the
    /// notification, `aLocaleChangeDropsWhatWasMadeBefore`.)
    @Test func rowLabelsAndFormatsFollowTheHourCycle() throws {
        var calendar = try swedish()
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 15)))
        let sent = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 14, minute: 20)))
        var labels = RowLabels()
        var parts = Locale.Components(identifier: "en_US")
        parts.hourCycle = .oneToTwelve
        calendar.locale = Locale(components: parts)
        let twelve = labels.label(sent, now: now, calendar: calendar)
        parts.hourCycle = .zeroToTwentyThree
        calendar.locale = Locale(components: parts)
        let twentyFour = labels.label(sent, now: now, calendar: calendar)
        #expect(twelve.contains("2"))
        #expect(!twelve.contains("14"))
        #expect(twentyFour.contains("14"))
    }

    /// The owner's own calendar, as the app uses it, labels as `rowLabel` does.
    @Test func rowLabelsOnTheOwnersCalendar() {
        let calendar = Calendar.autoupdatingCurrent
        let now = Date()
        var labels = RowLabels()
        for days in [0, 1, 3, 30, 400] {
            let date = now.addingTimeInterval(-Double(days) * 86_400)
            #expect(labels.label(date, now: now, calendar: calendar) == DaySections.rowLabel(date, now: now, calendar: calendar))
        }
    }

    /// The system's language or format settings changed (24-hour time, a date format of one's
    /// own): what was made before is not used again, by the formatters nor by a list's labels.
    @Test func aLocaleChangeDropsWhatWasMadeBefore() throws {
        // A time zone and language no other test uses, so the stale formatter is this test's alone.
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "is_IS")
        calendar.timeZone = try #require(TimeZone(identifier: "Pacific/Chatham"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 15)))
        let sent = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 9, minute: 20)))
        let right = DaySections.rowLabel(sent, now: now, calendar: calendar)
        let stale = DateFormatter()
        stale.dateFormat = "'stale'"
        DaySections.keep(stale, template: "jmm", calendar: calendar)
        var labels = RowLabels()
        #expect(labels.label(sent, now: now, calendar: calendar) == "stale")
        NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        #expect(DaySections.rowLabel(sent, now: now, calendar: calendar) == right)
        #expect(labels.label(sent, now: now, calendar: calendar) == right)
    }
}
