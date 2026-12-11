// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient
import Synchronization

/// The rows of one day, under its title.
public struct DaySection: Identifiable, Equatable, Sendable {
    public var id: Date
    public var title: String
    public var rows: [MailRow]
    /// What each row shows at its right (`DaySections.rowLabel`), by its id: worked out as the rows
    /// are grouped and as they change, so a list that is drawn works out none.
    public var labels: [String: String] = [:]

    /// The label every row of the day shows; nil for today, where each row shows its time.
    private var dayLabel: String?

    init(id: Date, title: String, rows: [MailRow], now: Date, calendar: Calendar) {
        self.id = id
        self.title = title
        self.rows = []
        dayLabel = DaySections.daysBefore(id, now: now, calendar: calendar) == 0
            ? nil : DaySections.rowLabel(id, now: now, calendar: calendar)
        for row in rows { insert(row, at: self.rows.endIndex, now: now, calendar: calendar) }
    }

    /// Puts the row in at `index`, with its label: the day's own, or for today the row's time.
    mutating func insert(_ row: MailRow, at index: Int, now: Date, calendar: Calendar) {
        rows.insert(row, at: index)
        labels[row.id] = dayLabel ?? DaySections.rowLabel(row.date, now: now, calendar: calendar)
    }

    /// Takes the row out, with its label.
    mutating func remove(_ id: String) {
        rows.removeAll { $0.id == id }
        labels[id] = nil
    }
}

/// Groups a list by day: Today, Yesterday, the weekday within a week, then the date.
public enum DaySections {
    public static func group(_ rows: [MailRow], now: Date, calendar: Calendar) -> [DaySection] {
        var sections: [DaySection] = []
        for row in rows {
            let day = calendar.startOfDay(for: min(row.date, now))
            if let last = sections.indices.last, sections[last].id == day {
                sections[last].insert(row, at: sections[last].rows.endIndex, now: now, calendar: calendar)
            } else {
                let title = title(day, now: now, calendar: calendar)
                sections.append(DaySection(id: day, title: title, rows: [row], now: now, calendar: calendar))
            }
        }
        return sections
    }

    static func daysBefore(_ date: Date, now: Date, calendar: Calendar) -> Int {
        let from = calendar.startOfDay(for: date)
        let to = calendar.startOfDay(for: now)
        return max(0, calendar.dateComponents([.day], from: from, to: to).day ?? 0)
    }

    static func title(_ day: Date, now: Date, calendar: Calendar) -> String {
        let locale = calendar.locale ?? .current
        switch daysBefore(day, now: now, calendar: calendar) {
        case 0: return L10n.string("Today", locale: locale)
        case 1: return L10n.string("Yesterday", locale: locale)
        case 2...6: return format(day, "EEEE", calendar: calendar)
        default:
            let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
            return format(day, sameYear ? "EEEEdMMMM" : "dMMMMy", calendar: calendar)
        }
    }

    /// What a row shows at its right: the time today, the weekday within a week, else the date.
    public static func rowLabel(_ date: Date, now: Date, calendar: Calendar) -> String {
        switch daysBefore(date, now: now, calendar: calendar) {
        case 0: return format(date, "jmm", calendar: calendar)
        case 1: return L10n.string("Yesterday", locale: calendar.locale ?? .current)
        case 2...6: return format(date, "EEEE", calendar: calendar)
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            return format(date, sameYear ? "dMMM" : "dMMMy", calendar: calendar)
        }
    }

    /// What a message's header shows in the reading view: the time today, otherwise the date and the time.
    public static func readingLabel(
        _ date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        if daysBefore(date, now: now, calendar: calendar) == 0 {
            return format(date, "jmm", calendar: calendar)
        }
        // By template, as the rows: `.shortened` writes 9:20 where the locale says 09:20.
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return format(date, sameYear ? "dMMMjmm" : "dMMMyjmm", calendar: calendar)
    }

    /// Formatters by template, calendar, locale and time zone: making one is
    /// slow, a list asks often. All dropped when the system's language or format settings change,
    /// which `changes` counts.
    private struct Formatters {
        var byKey: [String: DateFormatter] = [:]
        var changes = 0
    }

    private static let formatters = Mutex(Formatters())

    /// Drops the formatters when the system's language or format settings change (24-hour time, a
    /// date format of one's own), which the locale's identifier does not show; set up once.
    private static let watchesLocale: Bool = {
        _ = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil
        ) { _ in
            formatters.withLock { kept in
                kept.byKey.removeAll()
                kept.changes &+= 1
            }
        }
        return true
    }()

    /// How many times the system's language or format settings changed while the app ran.
    static var localeChanges: Int {
        _ = watchesLocale
        return formatters.withLock { $0.changes }
    }

    private static func key(_ template: String, calendar: Calendar) -> String {
        let locale = calendar.locale ?? .current
        return [template, "\(calendar.identifier)", locale.identifier, calendar.timeZone.identifier]
            .joined(separator: "|")
    }

    /// Keeps `formatter` for the template and calendar, as if made for them; for the tests.
    static func keep(_ formatter: DateFormatter, template: String, calendar: Calendar) {
        _ = watchesLocale
        let key = key(template, calendar: calendar)
        formatters.withLock { $0.byKey[key] = formatter }
    }

    static func format(_ date: Date, _ template: String, calendar: Calendar) -> String {
        _ = watchesLocale
        let locale = calendar.locale ?? .current
        let key = key(template, calendar: calendar)
        return formatters.withLock { kept in
            if let formatter = kept.byKey[key] { return formatter.string(from: date) }
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            if kept.byKey.count > 64 { kept.byKey.removeAll() }
            kept.byKey[key] = formatter
            return formatter.string(from: date)
        }
    }
}

/// A list grouped by day, kept as rows change: a row taken out or put in touches its own day
/// alone, so an update of a few rows does no work that grows with the list. The rows of a day are
/// newest first (by date, then id), as the engine lists them.
struct DayGrouping {
    private(set) var sections: [DaySection] = []
    /// Each row's day, by its id.
    private var dayOf: [String: Date] = [:]
    /// The day and the calendar the titles and labels were worked out on.
    private var groupedOn: LabelContext?

    /// How many rows there are.
    var count: Int { dayOf.count }

    func contains(_ id: String) -> Bool { dayOf[id] != nil }

    /// The row with the id, found within its own day.
    func row(_ id: String) -> MailRow? {
        guard let day = dayOf[id], let section = sections.first(where: { $0.id == day }) else { return nil }
        return section.rows.first { $0.id == id }
    }

    /// Whether the titles and labels were worked out on another day than `now`'s (Today is now
    /// Yesterday), in another time zone or another language.
    func isStale(now: Date, calendar: Calendar) -> Bool {
        groupedOn != LabelContext(calendar, day: calendar.startOfDay(for: now))
    }

    /// Groups the rows, newest first, from nothing.
    mutating func regroup(_ rows: [MailRow], now: Date, calendar: Calendar) {
        sections = DaySections.group(rows, now: now, calendar: calendar)
        dayOf = [:]
        for section in sections {
            for row in section.rows { dayOf[row.id] = section.id }
        }
        groupedOn = LabelContext(calendar, day: calendar.startOfDay(for: now))
    }

    /// Takes the rows out (by id) and puts the others in, each in its own day; a day left empty
    /// goes. On another day than the one grouped on, everything is grouped again.
    mutating func apply(removing removed: [MailRow], inserting added: [MailRow], now: Date, calendar: Calendar) {
        guard !isStale(now: now, calendar: calendar) else {
            let gone = Set((removed + added).map(\.id))
            var rows = sections.flatMap(\.rows).filter { !gone.contains($0.id) }
            for row in added { rows.insert(row, at: rows.firstIndex { Self.before(row, $0) } ?? rows.endIndex) }
            regroup(rows, now: now, calendar: calendar)
            return
        }
        for row in removed { take(row.id) }
        for row in added {
            take(row.id)
            put(row, now: now, calendar: calendar)
        }
    }

    /// Whether `row` comes before `other`: newer, or as new with the greater id.
    static func before(_ row: MailRow, _ other: MailRow) -> Bool {
        row.date != other.date ? row.date > other.date : row.id > other.id
    }

    private mutating func take(_ id: String) {
        guard let day = dayOf.removeValue(forKey: id), let index = sections.firstIndex(where: { $0.id == day }) else {
            return
        }
        sections[index].remove(id)
        if sections[index].rows.isEmpty { sections.remove(at: index) }
    }

    private mutating func put(_ row: MailRow, now: Date, calendar: Calendar) {
        let day = calendar.startOfDay(for: min(row.date, now))
        dayOf[row.id] = day
        if let index = sections.firstIndex(where: { $0.id == day }) {
            let rows = sections[index].rows
            // The first row it comes before, found by halves: the day's rows are in order.
            var low = rows.startIndex
            var high = rows.endIndex
            while low < high {
                let middle = low + (high - low) / 2
                if Self.before(row, rows[middle]) { high = middle } else { low = middle + 1 }
            }
            sections[index].insert(row, at: low, now: now, calendar: calendar)
            return
        }
        let title = DaySections.title(day, now: now, calendar: calendar)
        let section = DaySection(id: day, title: title, rows: [row], now: now, calendar: calendar)
        sections.insert(section, at: sections.firstIndex { $0.id < day } ?? sections.endIndex)
    }
}

/// A list's row labels, each worked out once for the day it is seen on: the list asks for every
/// row's on each update, and a label changes only with the day, the time zone or the language.
struct RowLabels {
    private var day: Range<Date>?
    private var context: LabelContext?
    private var labels: [Date: String] = [:]

    /// The label `DaySections.rowLabel` gives the date, known once worked out for this day.
    mutating func label(_ date: Date, now: Date, calendar: Calendar) -> String {
        let current = LabelContext(calendar)
        if day?.contains(now) != true || context != current {
            labels = [:]
            day = calendar.dateInterval(of: .day, for: now).map { $0.start..<$0.end }
            context = current
        }
        if let known = labels[date] { return known }
        let made = DaySections.rowLabel(date, now: now, calendar: calendar)
        if labels.count >= 4_096 { labels.removeAll() }
        labels[date] = made
        return made
    }
}

/// What a list's titles and labels were worked out for: the calendar, its time zone and language,
/// the system's format settings as they were (`DaySections.localeChanges`), and the day when it
/// matters.
struct LabelContext: Equatable {
    var calendar: Calendar.Identifier
    var zone: TimeZone
    var locale: Locale?
    var localeChanges: Int
    var day: Date?

    init(_ calendar: Calendar, day: Date? = nil) {
        self.calendar = calendar.identifier
        zone = calendar.timeZone
        locale = calendar.locale
        localeChanges = DaySections.localeChanges
        self.day = day
    }
}
