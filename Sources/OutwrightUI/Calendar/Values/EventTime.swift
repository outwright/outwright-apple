// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightClient

/// A DTSTART, DTEND, RECURRENCE-ID or UNTIL value, as the editor's pickers read and write the
/// engine's edit times.
public enum EventTime: Sendable, Equatable, Codable {
    /// An all-day date.
    case date(year: Int, month: Int, day: Int)
    /// Local wall time with no zone: it follows the phone.
    case floating(DateComponents)
    /// Wall time in a zone, by its IANA id (the engine resolves every other name it can).
    case zoned(DateComponents, zone: String)
    case utc(Date)

    /// The instant this time names on a phone in `phoneZone`; nil when the time is not a valid date.
    /// A `.zoned` time whose zone the system does not know is phone-local. A wall time in a spring
    /// gap moves forward by the gap; one in the repeated hour takes the first.
    public func instant(in phoneZone: TimeZone) -> Date? {
        switch self {
        case let .date(year, month, day):
            Self.instant(DateComponents(year: year, month: month, day: day), in: phoneZone)
        case let .floating(wall):
            Self.instant(wall, in: phoneZone)
        case let .zoned(wall, zone):
            Self.instant(wall, in: TimeZone(identifier: zone) ?? phoneZone)
        case let .utc(date):
            date
        }
    }

    /// A wall time's instant in a zone (proleptic Gregorian, as the engine counts); nil for a wall
    /// time that is no date in years 1...9999.
    private static func instant(_ wall: DateComponents, in zone: TimeZone) -> Date? {
        ProlepticClock.instant(wall, in: zone)
    }
}

extension EventTime {
    /// The engine's edit time as the editor's kind of time.
    init(_ time: EditTime) {
        switch time {
        case let .day(year, month, day): self = .date(year: year, month: month, day: day)
        case let .floating(wall): self = .floating(wall)
        case let .utc(instant): self = .utc(instant)
        case let .zoned(wall, zone): self = .zoned(wall, zone: zone)
        }
    }

    /// The time as the engine's edit time.
    var editTime: EditTime {
        switch self {
        case let .date(year, month, day): .day(year: year, month: month, day: day)
        case let .floating(wall): .floating(wall)
        case let .utc(instant): .utc(instant)
        case let .zoned(wall, zone): .zoned(wall, zone: zone)
        }
    }
}
