// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// What the calendar's views read of an engine occurrence beside its fields.
extension CalendarEventRow {
    /// The same for an occurrence however often it is read.
    var occurrenceKey: String { "\(id).\(occurrence ?? "")" }

    /// Drawn striped: tentative, the owner's tentative answer, or an invitation not answered.
    var isTentative: Bool {
        status == "tentative" || response == "tentative" || (invitation && response == "needsAction")
    }

    /// The title, or what stands for none.
    var shownTitle: String { title.isEmpty ? L10n.string("(No title)") : title }

    /// An all-day event's first day as a number that sorts like the days (20261110).
    var allDayFirst: Int? { allDay ? startDay.flatMap(Self.key) : nil }

    /// The day after an all-day event's last, as `allDayFirst` counts days.
    var allDayAfter: Int? {
        guard allDay, let last = endDay.flatMap(Self.key), let first = allDayFirst else { return nil }
        return Self.next(max(last, first))
    }

    /// The occurrence this row names, for a request: its token for a series' occurrence.
    var request: EventRequest { EventRequest(event: id, occurrence: occurrence) }

    /// `2026-11-20` as 20261120.
    static func key(_ day: String) -> Int? {
        let parts = day.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let date = Int(parts[2]),
            (1...9_999).contains(year), (1...12).contains(month), (1...31).contains(date)
        else { return nil }
        return year * 10_000 + month * 100 + date
    }

    /// The day after a key's day.
    static func next(_ key: Int) -> Int {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = DateComponents(year: key / 10_000, month: key / 100 % 100, day: key % 100)
        guard let day = utc.date(from: parts), let after = utc.date(byAdding: .day, value: 1, to: day) else {
            return key + 1
        }
        let next = utc.dateComponents([.year, .month, .day], from: after)
        return (next.year ?? 0) * 10_000 + (next.month ?? 0) * 100 + (next.day ?? 0)
    }
}

/// What the calendar's views read of an engine calendar beside its fields.
extension CalendarRow {
    /// The colour as 0xRRGGBB, the grey of none when its text is none.
    var colorValue: Int { rgb ?? 0x8A8F98 }

    /// The calendar with another colour (0xRRGGBB).
    func colored(_ value: Int) -> CalendarRow {
        var row = self
        row.color = CalendarColors.text(value)
        return row
    }
}
