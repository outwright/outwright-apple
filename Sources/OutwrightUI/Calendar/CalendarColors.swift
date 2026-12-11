// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// The owner's own colour for a calendar, kept on the phone (`SettingsKeys.calendarColors`, by the
/// calendar's id) over the colour the server or the palette gives it.
enum CalendarColors {
    /// Every colour chosen, by calendar.
    static func chosen(_ defaults: UserDefaults) -> [String: Int] {
        guard let stored = defaults.dictionary(forKey: SettingsKeys.calendarColors) else { return [:] }
        var result: [String: Int] = [:]
        for (key, value) in stored {
            guard let color = value as? Int else { continue }
            result[key] = color & 0xFF_FFFF
        }
        return result
    }

    /// Chooses the calendar's colour; nil goes back to its own.
    static func choose(_ color: Int?, for id: String, in defaults: UserDefaults) {
        var stored = defaults.dictionary(forKey: SettingsKeys.calendarColors) ?? [:]
        stored[id] = color.map { $0 & 0xFF_FFFF }
        if stored.isEmpty {
            defaults.removeObject(forKey: SettingsKeys.calendarColors)
        } else {
            defaults.set(stored, forKey: SettingsKeys.calendarColors)
        }
    }

    /// The calendar with the colour the owner chose for it, if any.
    static func applied(_ calendar: CalendarRow, _ chosen: [String: Int]) -> CalendarRow {
        guard let color = chosen[calendar.id] else { return calendar }
        return calendar.colored(color)
    }

    /// `#RRGGBB` for 0xRRGGBB.
    static func text(_ color: Int) -> String {
        let hex = String(color & 0xFF_FFFF, radix: 16, uppercase: true)
        return "#" + String(repeating: "0", count: max(6 - hex.count, 0)) + hex
    }
}

extension CalendarModel {
    /// The owner's own colour for a calendar, kept on the phone; nil goes back to the calendar's.
    func setColor(_ color: Int?, of id: String) {
        CalendarColors.choose(color, for: id, in: defaults)
        reload()
    }
}
