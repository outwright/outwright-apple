// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

let stockholm = TimeZone(identifier: "Europe/Stockholm") ?? .gmt

/// A Gregorian calendar in Stockholm with the given locale.
func phoneCalendar(_ locale: String = "sv_SE") -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = stockholm
    calendar.locale = Locale(identifier: locale)
    return calendar
}

/// Tuesday 10 November 2026, 10:30 in Stockholm.
let calendarNow: Date = phoneCalendar().date(
    from: DateComponents(year: 2026, month: 11, day: 10, hour: 10, minute: 30)) ?? .distantPast

/// The instant of a wall time in Stockholm on November `day` 2026.
func stockholmTime(day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    phoneCalendar().date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))
        ?? .distantPast
}

/// Empty defaults of a suite of their own.
func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "test.\(UUID().uuidString)") ?? .standard
}

/// A clock a test moves on.
@MainActor final class TestClock {
    var now = calendarNow
}

/// The instant of a UTC wall time.
func utcTime(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    return utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))
        ?? .distantPast
}

