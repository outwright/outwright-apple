// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// What the Propose a new time sheet holds: the new start and end (from the meeting's own), the
/// answer that goes with it, Tentative or Decline, and a note to the organiser. For an all-day
/// meeting the times are days, shown and picked in the phone's calendar.
struct ProposeTimeModel: Equatable {
    /// The whole event, or the one occurrence the proposal is for.
    let scope: EventScope
    let allDay: Bool
    var start: Date
    var end: Date
    var answer: InvitationAnswer = .tentative
    var note = ""
    /// The longest note sent: the engine's bound, or less where a test sets it.
    let maxNote: Int

    /// The answers a proposal goes with, the first the default (as Outlook pairs them).
    static let answers: [InvitationAnswer] = [.tentative, .decline]
    /// The longest note the engine takes (`model.MaxComment`).
    static let maxNote = 2_000

    init(event: CalendarEventRow, scope: EventScope, phone: Calendar, maxNote: Int = ProposeTimeModel.maxNote) {
        self.scope = scope
        self.maxNote = maxNote
        allDay = event.allDay
        if event.allDay {
            // A day's start in UTC, as the event gives it, becomes the same day in the phone's calendar.
            start = Self.day(event.start, from: Self.utc, to: phone)
            end = Self.day(max(event.end, event.start), from: Self.utc, to: phone)
        } else {
            start = event.start
            end = max(event.end, event.start)
        }
    }

    /// Send is offered: the end is after the start (for days, the last day not before the first).
    var canSend: Bool { allDay ? end >= start : end > start }

    /// The note as it goes: trimmed, within the engine's bound; nil for none.
    var sentNote: String? {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maxNote))
    }

    /// The times as the engine takes them: for days, each day's start in UTC.
    func sentTimes(phone: Calendar) -> (start: Date, end: Date) {
        guard allDay else { return (start, end) }
        return (Self.day(start, from: phone, to: Self.utc), Self.day(end, from: phone, to: Self.utc))
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// The start of the day `date` falls on in `from`, as that same day in `to`.
    private static func day(_ date: Date, from: Calendar, to: Calendar) -> Date {
        let parts = from.dateComponents([.year, .month, .day], from: date)
        return to.date(from: parts) ?? date
    }
}
