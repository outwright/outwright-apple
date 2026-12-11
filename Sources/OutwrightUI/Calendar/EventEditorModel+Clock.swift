// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

extension EventEditorModel {
    // MARK: The day and the times of day, as the Mac's editor picks them

    /// The calendar the pickers read in: the event's zone, the phone's for an all-day event.
    var pickerCalendar: Calendar {
        var calendar = phone
        calendar.timeZone = pickerZone
        return calendar
    }

    /// The start's day; picking another keeps the time and the length.
    var startDay: Date {
        get { pickerCalendar.startOfDay(for: start) }
        set { start = at(minute: isAllDay ? 0 : startMinute, on: newValue) }
    }

    /// The end's day (an all-day event's last day); picking another keeps the time.
    var endDay: Date {
        get { pickerCalendar.startOfDay(for: end) }
        set { end = at(minute: isAllDay ? 0 : Self.minute(of: end, in: pickerCalendar), on: newValue) }
    }

    /// The start's time of day in minutes; setting it keeps the day and the length.
    var startMinute: Int {
        get { Self.minute(of: start, in: pickerCalendar) }
        set { start = at(minute: newValue, on: start) }
    }

    /// The start's day at a time of day on the clock, as the start's list says it.
    func startInstant(minute: Int) -> Date { at(minute: minute, on: startDay) }

    /// Every half hour of the day, and the start's own time when it is between them.
    var startMinuteChoices: [Int] {
        let halves = Array(stride(from: 0, to: 24 * 60, by: 30))
        return halves.contains(startMinute) ? halves : (halves + [startMinute]).sorted()
    }

    /// The end's choices as lengths from the start, in minutes: none, a quarter, then every half hour
    /// up to a day, and the event's own length when it is between them.
    var endLengthChoices: [Int] {
        let lengths = [0, 15] + Array(stride(from: 30, to: 24 * 60, by: 30))
        let current = durationMinutes
        return lengths.contains(current) ? lengths : (lengths + [current]).sorted()
    }

    /// A time of day typed for the start; false, changing nothing, when it is no time.
    func setStart(typed text: String) -> Bool {
        guard let minute = Self.minuteOfDay(typed: text, locale: phone.locale) else { return false }
        startMinute = minute
        return true
    }

    /// A time of day typed for the end: the first such time from the start on; false, changing
    /// nothing, when it is no time.
    func setEnd(typed text: String) -> Bool {
        guard let minute = Self.minuteOfDay(typed: text, locale: phone.locale) else { return false }
        var candidate = at(minute: minute, on: start)
        if candidate < start { candidate = pickerCalendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate }
        end = candidate
        return true
    }

    /// An instant's time of day in minutes.
    static func minute(of instant: Date, in calendar: Calendar) -> Int {
        let clock = calendar.dateComponents([.hour, .minute], from: instant)
        return (clock.hour ?? 0) * 60 + (clock.minute ?? 0)
    }

    /// The instant at a time of day on a day, read in the pickers' calendar.
    private func at(minute: Int, on day: Date) -> Date {
        let clamped = min(max(minute, 0), 24 * 60 - 1)
        let calendar = pickerCalendar
        return calendar.date(bySettingHour: clamped / 60, minute: clamped % 60, second: 0, of: day)
            ?? calendar.startOfDay(for: day)
    }

    /// A typed time of day in minutes: "9", "930", "16:45", "16.45", "4:45 pm", "4pm", or a time as
    /// the owner's language writes it ("오후 4:45"); nil for text that is no time.
    static func minuteOfDay(typed text: String, locale: Locale? = nil) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count <= 24 else { return nil }
        if let minute = typedClock(trimmed) { return minute }
        guard let locale else { return nil }
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.locale = locale
        style.timeZone = EditorTimes.utc.timeZone
        style.calendar = EditorTimes.utc
        guard let parsed = try? style.parse(trimmed) else { return nil }
        // A day period ICU reads back wrongly ("中午12:00", noon, comes back as midnight): the hour
        // that says the text again, else the one read.
        let instant = [parsed, parsed.addingTimeInterval(12 * 3_600)].first { $0.formatted(style) == trimmed } ?? parsed
        return minute(of: instant, in: EditorTimes.utc)
    }

    /// "9", "930", "16:45", "16.45", "4:45 pm", "4 p.m." in minutes.
    private static func typedClock(_ text: String) -> Int? {
        var rest = text.lowercased()
        guard rest.count <= 12 else { return nil }
        var meridiem: String?
        for suffix in ["a.m.", "p.m.", "a.m", "p.m", "am", "pm", "a", "p"] where rest.hasSuffix(suffix) {
            meridiem = String(suffix.prefix(1))
            rest = String(rest.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        guard let (hour, minute) = clock(rest), (0...59).contains(minute) else { return nil }
        switch meridiem {
        case "a":
            guard (1...12).contains(hour) else { return nil }
            return (hour % 12) * 60 + minute
        case "p":
            guard (1...12).contains(hour) else { return nil }
            return (hour % 12 + 12) * 60 + minute
        default:
            guard (0...23).contains(hour) else { return nil }
            return hour * 60 + minute
        }
    }

    /// Hours and minutes from "9", "930", "0930", "9:30" or "9.30".
    private static func clock(_ text: String) -> (Int, Int)? {
        func number(_ part: Substring, digits: ClosedRange<Int>) -> Int? {
            guard digits.contains(part.count), part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(part)
        }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            .flatMap { $0.split(separator: ".", omittingEmptySubsequences: false) }
        switch parts.count {
        case 1:
            let whole = Substring(text)
            guard number(whole, digits: 1...4) != nil else { return nil }
            if whole.count <= 2 { return number(whole, digits: 1...2).map { ($0, 0) } }
            guard let hour = number(whole.dropLast(2), digits: 1...2),
                let minute = number(whole.suffix(2), digits: 2...2)
            else { return nil }
            return (hour, minute)
        case 2:
            guard let first = parts.first, let last = parts.last, let hour = number(first, digits: 1...2),
                let minute = number(last, digits: 2...2)
            else { return nil }
            return (hour, minute)
        default:
            return nil
        }
    }
}
