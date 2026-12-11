// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The repeat picker's presets and the custom repeat screen's pattern: which rule each gives, which
/// rules they can show, and the rule a pattern writes back.
@Suite struct RepeatPatternTests {
    private let phone = phoneCalendar()
    /// Tuesday 10 November 2026 at 9, the second Tuesday of the month.
    private var start: Date { stockholmTime(day: 10, 9) }

    // MARK: - The presets

    @Test(arguments: RepeatChoice.offered)
    func everyPresetIsTheChoiceOfItsOwnRule(choice: RepeatChoice) {
        #expect(RepeatChoice.of(choice.rule, start: start, phone: phone) == choice)
    }

    @Test func customIsNeverItselfARule() {
        #expect(RepeatChoice.custom.rule == nil)
        #expect(RepeatChoice.never.rule == nil)
    }

    @Test func aRuleOnTheStartsOwnDayIsStillThePreset() {
        #expect(RepeatChoice.of(.init(freq: .weekly, byDay: [.init(weekday: 2)]), start: start, phone: phone) == .weekly)
        #expect(
            RepeatChoice.of(.init(freq: .weekly, interval: 2, byDay: [.init(weekday: 2)]), start: start, phone: phone)
                == .everyTwoWeeks)
        #expect(RepeatChoice.of(.init(freq: .monthly, byMonthDay: [10]), start: start, phone: phone) == .monthly)
        #expect(
            RepeatChoice.of(.init(freq: .yearly, byMonthDay: [10], byMonth: [11]), start: start, phone: phone) == .yearly)
    }

    @Test func aRuleThatSaysMoreThanAPresetIsCustom() {
        let custom: [RecurrenceRule] = [
            .init(freq: .daily, count: 5),
            .init(freq: .daily, until: .day(year: 2026, month: 12, day: 1)),
            .init(freq: .daily, interval: 3),
            .init(freq: .weekly, byDay: [.init(weekday: 3)]),
            .init(freq: .weekly, interval: 3),
            .init(freq: .weekly, byDay: [.init(weekday: 2), .init(weekday: 4)]),
            .init(freq: .monthly, byMonthDay: [11]),
            .init(freq: .monthly, byDay: [.init(weekday: 2, ordinal: 2)]),
            .init(freq: .yearly, byMonth: [12]),
            .init(freq: .hourly),
            .init(freq: .daily, byHour: [9]),
            .init(freq: .daily, weekStart: 7),
            .init(freq: .daily, otherParts: ["X-NAME=1"]),
        ]
        for rule in custom {
            #expect(RepeatChoice.of(rule, start: start, phone: phone) == .custom, "\(rule)")
        }
        #expect(RepeatChoice.of(nil, start: start, phone: phone) == .never)
    }

    // MARK: - The custom pattern

    @Test func aNewPatternIsWeeklyOnTheStartsWeekdayWithNoEnd() {
        let pattern = CustomRepeat(start: start, phone: phone)
        #expect(pattern.frequency == .weekly)
        #expect(pattern.interval == 1)
        #expect(pattern.weekdays == [2])
        #expect(pattern.end == .never)
    }

    @Test func theWeekOfTheMonthCountsTheFifthAsTheLast() {
        #expect([1, 7, 8, 14, 15, 21, 22, 28, 29, 31].map(CustomRepeat.ordinal(day:)) == [1, 1, 2, 2, 3, 3, 4, 4, -1, -1])
    }

    @Test func rulesTheScreenShowsComeBackAsTheSameRule() throws {
        let zoned = EventTime.zoned(Cal.wall(2026, 11, 10, 9), zone: "Europe/Stockholm")
        let rules: [RecurrenceRule] = [
            .init(freq: .daily, interval: 3),
            .init(freq: .weekly, interval: 2, byDay: [.init(weekday: 2), .init(weekday: 4)]),
            .init(freq: .monthly),
            .init(freq: .monthly, byDay: [.init(weekday: 2, ordinal: 2)]),
            .init(freq: .yearly, count: 4),
        ]
        for rule in rules {
            let pattern = try #require(CustomRepeat(rule: rule, start: start, phone: phone), "\(rule)")
            #expect(pattern.rule(startTime: zoned, start: start, phone: phone) == rule)
        }
    }

    @Test func aMonthlyWeekdayBySetPosIsTheSameWeekday() throws {
        let rule = RecurrenceRule(freq: .monthly, byDay: [.init(weekday: 2)], bySetPos: [2])
        let pattern = try #require(CustomRepeat(rule: rule, start: start, phone: phone))
        #expect(pattern.frequency == .monthly)
        #expect(pattern.monthlyBy == .weekday)
    }

    @Test func aWeeklyRuleWithNoDaysRepeatsOnTheStartsWeekday() throws {
        let pattern = try #require(CustomRepeat(rule: .init(freq: .weekly), start: start, phone: phone))
        #expect(pattern.weekdays == [2])
        var none = pattern
        none.weekdays = []
        let floating = EventTime.floating(Cal.wall(2026, 11, 10, 9))
        #expect(none.rule(startTime: floating, start: start, phone: phone).byDay == [.init(weekday: 2)])
    }

    @Test func rulesThatSayMoreThanTheScreenShowsAreNotPatterns() {
        let rules: [RecurrenceRule] = [
            .init(freq: .hourly),
            .init(freq: .daily, byDay: [.init(weekday: 1)]),
            .init(freq: .weekly, byDay: [.init(weekday: 2, ordinal: 1)]),
            .init(freq: .weekly, byMonth: [3]),
            .init(freq: .monthly, byMonth: [3]),
            .init(freq: .monthly, byMonthDay: [12]),
            .init(freq: .monthly, byDay: [.init(weekday: 3, ordinal: 2)]),
            .init(freq: .monthly, byDay: [.init(weekday: 2, ordinal: 3)]),
            .init(freq: .monthly, byDay: [.init(weekday: 2)], bySetPos: [3]),
            .init(freq: .monthly, byDay: [.init(weekday: 2), .init(weekday: 4)]),
            .init(freq: .yearly, byMonth: [10]),
            .init(freq: .yearly, byDay: [.init(weekday: 2)]),
            .init(freq: .daily, byYearDay: [100]),
            .init(freq: .daily, weekStart: 7),
            .init(freq: .daily, skip: .forward),
        ]
        for rule in rules {
            #expect(CustomRepeat(rule: rule, start: start, phone: phone) == nil, "\(rule)")
        }
    }

    @Test func theFifthWeekdayRepeatsOnTheLast() {
        // Tuesday 29 December 2026, the fifth Tuesday of its month.
        let late = phone.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 9)) ?? .distantPast
        var pattern = CustomRepeat(start: late, phone: phone)
        pattern.frequency = .monthly
        pattern.monthlyBy = .weekday
        let rule = pattern.rule(startTime: .utc(late), start: late, phone: phone)
        #expect(rule.byDay == [.init(weekday: 2, ordinal: -1)])
        #expect(CustomRepeat(rule: rule, start: late, phone: phone)?.monthlyBy == .weekday)
    }

    @Test func anEndAfterACountIsKeptWithinItsBounds() {
        var pattern = CustomRepeat(start: start, phone: phone)
        let time = EventTime.utc(start)
        pattern.end = .after(5000)
        #expect(pattern.rule(startTime: time, start: start, phone: phone).count == CustomRepeat.counts.upperBound)
        pattern.end = .after(0)
        #expect(pattern.rule(startTime: time, start: start, phone: phone).count == CustomRepeat.counts.lowerBound)
    }

    /// UNTIL is the day's end: a date for an all-day event, the local time for a floating one, UTC
    /// otherwise (RFC 5545 › 3.3.10).
    @Test func anEndOnADayIsWrittenAsTheStartsKindOfTime() throws {
        var pattern = CustomRepeat(start: start, phone: phone)
        let last = stockholmTime(day: 20, 14)
        pattern.end = .onDay(last)

        let allDay = pattern.rule(startTime: .date(year: 2026, month: 11, day: 10), start: start, phone: phone)
        #expect(allDay.until == .day(year: 2026, month: 11, day: 20))

        let floating = pattern.rule(startTime: .floating(Cal.wall(2026, 11, 10, 9)), start: start, phone: phone)
        #expect(floating.until == .floating(Cal.wall(2026, 11, 20, 23, 59)))

        let zoned = pattern.rule(
            startTime: .zoned(Cal.wall(2026, 11, 10, 9), zone: "Europe/Stockholm"), start: start, phone: phone)
        let endOfDay = stockholmTime(day: 21, 0).addingTimeInterval(-1)
        #expect(zoned.until == .utc(endOfDay))

        let read = try #require(CustomRepeat(rule: zoned, start: start, phone: phone))
        guard case let .onDay(day) = read.end else {
            Issue.record("no end day")
            return
        }
        #expect(phone.isDate(day, inSameDayAs: last))
    }
}
