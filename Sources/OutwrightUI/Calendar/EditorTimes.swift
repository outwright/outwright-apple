// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Wall-clock arithmetic for the event editor: an `EventTime` read as the wall time it names, and a
/// picked instant written as the same kind of time.
enum EditorTimes {
    /// Gregorian in UTC, for the pickers and for moving an instant by days; wall times and instants
    /// are turned into each other by `ProlepticClock`, as the engine counts them.
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// The wall time a value names: midnight for a date, the UTC clock for a UTC time.
    static func wall(_ time: EventTime) -> DateComponents {
        switch time {
        case let .date(year, month, day):
            DateComponents(year: year, month: month, day: day, hour: 0, minute: 0, second: 0)
        case let .floating(wall), let .zoned(wall, _):
            DateComponents(
                year: wall.year, month: wall.month, day: wall.day, hour: wall.hour ?? 0, minute: wall.minute ?? 0,
                second: wall.second ?? 0)
        case let .utc(date):
            ProlepticClock.wall(of: date, in: .gmt) ?? ProlepticClock.wall(seconds: 0)
        }
    }

    /// The wall time's day, as midnight UTC.
    static func day(_ wall: DateComponents) -> Date {
        let day = DateComponents(year: wall.year, month: wall.month, day: wall.day)
        return Date(timeIntervalSince1970: TimeInterval(ProlepticClock.seconds(day) ?? 0))
    }

    /// Seconds of wall time from 1970, nil for a wall time that is no date.
    static func seconds(_ wall: DateComponents) -> Int? {
        ProlepticClock.seconds(wall)
    }

    /// The same kind of time as `template` at an instant (read in `phone` for a date or floating time).
    static func make(like template: EventTime, at instant: Date, phone: Calendar) -> EventTime {
        switch template {
        case .date:
            let day = ProlepticClock.wall(of: instant, in: phone.timeZone)
            return .date(year: day?.year ?? 1970, month: day?.month ?? 1, day: day?.day ?? 1)
        case .floating:
            return .floating(clock(instant, in: phone.timeZone))
        case let .zoned(_, zone):
            return .zoned(clock(instant, in: zoneNamed(zone) ?? phone.timeZone), zone: zone)
        case .utc:
            return .utc(instant)
        }
    }

    /// The wall clock of an instant in a zone, to the minute.
    static func clock(_ instant: Date, in zone: TimeZone) -> DateComponents {
        var wall = ProlepticClock.wall(of: instant, in: zone) ?? ProlepticClock.wall(seconds: 0)
        wall.second = 0
        return wall
    }

    /// Wall seconds from `from` to `to`, each read as the wall time it names.
    static func distance(from: EventTime, to: EventTime) -> Int? {
        guard let start = seconds(wall(from)), let end = seconds(wall(to)) else { return nil }
        let (difference, overflow) = end.subtractingReportingOverflow(start)
        return overflow ? nil : difference
    }

    /// A zone Foundation knows by the name (the engine gives a zone by its IANA id).
    static func zoneNamed(_ tzid: String) -> TimeZone? {
        tzid.utf8.count <= 128 ? TimeZone(identifier: tzid) : nil
    }

    /// ISO weekday (1 = Monday ... 7 = Sunday) of a date in the phone's calendar.
    static func isoWeekday(_ date: Date, _ phone: Calendar) -> Int {
        (phone.component(.weekday, from: date) + 5) % 7 + 1
    }
}
