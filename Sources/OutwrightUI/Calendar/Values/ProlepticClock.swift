// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Wall times and instants on the proleptic Gregorian calendar, as the engine counts them (Go's
/// `time`): Foundation's Gregorian calendar turns Julian before 15 October 1582, which would put an
/// early event days away from where the engine has it.
enum ProlepticClock {
    /// Days from 1970-01-01 to a date (month 1...12); any day of the month counts on from its first.
    static func days(year: Int, month: Int, day: Int) -> Int {
        let shifted = month <= 2 ? year - 1 : year
        let era = (shifted >= 0 ? shifted : shifted - 399) / 400
        let yearOfEra = shifted - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// The date `days` after 1970-01-01: its year, month and day.
    static func date(days: Int) -> DateComponents {
        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        return DateComponents(year: yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month: month, day: day)
    }

    /// Days in a month of a year.
    static func daysIn(year: Int, month: Int) -> Int {
        switch month {
        case 2: year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// Seconds from 1970 of a wall time read as UTC's clock; a day, hour, minute or second past its
    /// range counts on. Nil without a year in 1...9999 and a month in 1...12, or with a field so far
    /// out it is no time near those years.
    static func seconds(_ wall: DateComponents) -> Int? {
        guard let year = wall.year, let month = wall.month, (1...9_999).contains(year), (1...12).contains(month)
        else { return nil }
        let limit = 10_000_000
        let day = wall.day ?? 1
        let hour = wall.hour ?? 0
        let minute = wall.minute ?? 0
        let second = wall.second ?? 0
        guard [day, hour, minute, second].allSatisfy({ $0.magnitude < limit }) else { return nil }
        return days(year: year, month: month, day: day) * 86_400 + hour * 3_600 + minute * 60 + second
    }

    /// The wall time of seconds from 1970 on UTC's clock.
    static func wall(seconds: Int) -> DateComponents {
        let (dayCount, rest) = (seconds.floorDivided(by: 86_400), seconds.floorModulo(86_400))
        var wall = date(days: dayCount)
        (wall.hour, wall.minute, wall.second) = (rest / 3_600, rest % 3_600 / 60, rest % 60)
        return wall
    }

    /// The wall clock of an instant in a zone, to the second; nil for an instant beyond years
    /// 1...9999.
    static func wall(of instant: Date, in zone: TimeZone) -> DateComponents? {
        let interval = instant.timeIntervalSince1970.rounded(.down)
        guard interval.magnitude < 300_000_000_000, let whole = Int(exactly: interval) else { return nil }
        let wall = Self.wall(seconds: whole + zone.secondsFromGMT(for: instant))
        guard let year = wall.year, (1...9_999).contains(year) else { return nil }
        return wall
    }

    /// The instant of a valid wall time in a zone (no day past its month, no hour past 23); nil
    /// otherwise. A wall time in a spring gap moves forward by the gap; one in a repeated hour takes
    /// the first.
    static func instant(_ wall: DateComponents, in zone: TimeZone) -> Date? {
        guard let year = wall.year, let month = wall.month, let day = wall.day, (1...9_999).contains(year),
            (1...12).contains(month), (1...daysIn(year: year, month: month)).contains(day)
        else { return nil }
        let hour = wall.hour ?? 0
        let minute = wall.minute ?? 0
        let second = wall.second ?? 0
        guard (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second) else { return nil }
        let clean = DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: min(second, 59))
        guard let local = seconds(clean) else { return nil }
        func offset(_ moment: Int) -> Int {
            zone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(moment)))
        }
        // The offsets in force a day either side: the wall time is in one of them, or in the gap
        // between them.
        let before = offset(local - 86_400)
        let after = offset(local + 86_400)
        let fits = [local - before, local - after].filter { offset($0) == local - $0 }
        return Date(timeIntervalSince1970: TimeInterval(fits.min() ?? (local - before)))
    }
}

extension Int {
    fileprivate func floorDivided(by divisor: Int) -> Int {
        let quotient = self / divisor
        return self % divisor < 0 ? quotient - 1 : quotient
    }

    fileprivate func floorModulo(_ divisor: Int) -> Int {
        let rest = self % divisor
        return rest < 0 ? rest + divisor : rest
    }
}
