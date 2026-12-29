// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient

enum EventEditError: Error, Equatable {
    /// No calendar to put the event in.
    case noCalendar
    case endBeforeStart
    /// The engine refused.
    case store
}

/// What the editor edits: the event's own fields, its times as the kind of time they are (an all-day
/// event's end the day after its last), its reminder and how it shows.
struct EventForm: Equatable {
    var title = ""
    var place = ""
    var notes = ""
    var start: EventTime
    var end: EventTime
    var reminder: Int?
    var showAs: ShowAs = .busy
    var isPrivate = false
}

/// The editor of one event: a new one (in the chosen calendar), one occurrence of a series, or the
/// series. It opens with what the engine gives for the occurrence or the series (`calendar.edit`),
/// and the engine applies what a change of the series' times means for its exceptions.
@Observable @MainActor
final class EventEditorModel {
    var details: EventForm
    var rule: RecurrenceRule? {
        didSet { keepsUnreadRule = false }
    }
    var calendar: String? {
        didSet { if calendar != oldValue, loaded { readKnown() } }
    }
    /// The read of the people known, for the guests' suggestions (`readKnown`).
    @ObservationIgnored var knownRead: Task<Void, Never>?
    /// Each calendar's account, as the calendars were read.
    @ObservationIgnored var calendarAccounts: [String: String] = [:]
    /// The people invited, other than the organiser.
    var people: [Address]
    /// The extra address a new meeting is organised from; empty for the account's own.
    var organizer = ""
    /// Where a new event can go: the calendars that can be written to, by account.
    var writableCalendars: [(account: ComposeAccount, calendars: [CalendarRow])] = []
    let editing: EventRequest?
    /// What `editing` opened: one occurrence, or the event (the whole series).
    let scope: EventScope
    /// The event and its calendars have been read.
    var loaded = false
    /// An address being typed among the people, not yet taken.
    var typing = ""
    /// The engine could not give the event to edit, or the calendars a new one can go in.
    var loadFailed = false
    /// The save running on the engine, and what it saves: the same Save again joins it, another
    /// (another scope, a changed form) runs after it.
    @ObservationIgnored var saving: Task<Result<String, EventEditError>, Never>?
    @ObservationIgnored var savingWhat: EventSave?
    /// A new event's save the engine did not answer: it may have made the event, so it is never
    /// saved as new again.
    @ObservationIgnored var madeUnconfirmed = false
    /// A save is running.
    var isSaving = false
    /// The calendar can't hold the repeat to save (a Microsoft 365 calendar's patterns), as the
    /// engine last said.
    private(set) var isOverLimits = false
    var zoneStorage: TimeZone

    /// The start the owner chose, while a weekly repeat has moved it to the repeat's first day.
    @ObservationIgnored var ruleAnchor: Date?
    @ObservationIgnored var movingForRule = false
    @ObservationIgnored let app: AppModel
    @ObservationIgnored let phone: Calendar
    /// The event's id; nil for a new one.
    @ObservationIgnored var eventID: String?
    /// The series repeats and has changed or removed occurrences, which a change of its times or rule
    /// drops.
    @ObservationIgnored var hasExceptions = false
    /// The details as the editor opened, to tell what the owner changed.
    @ObservationIgnored var opened: EventForm
    @ObservationIgnored var openedPeople: [String] = []
    /// The guests as the editor opened them, to take off by address.
    @ObservationIgnored var openedGuests: [OutwrightClient.MailAddress] = []
    /// How many guests there are beyond those the editor lists (the engine lists 100): kept as they
    /// are whatever the people listed become.
    public internal(set) var morePeople = 0
    @ObservationIgnored var openedRule: RecurrenceRule?
    /// The rule's text as the engine gave it, saved back as it came while the rule could not be read.
    @ObservationIgnored var openedRuleText: String?
    /// The series' rule could not be read (`openedRuleText` holds it) and no repeat was chosen since:
    /// it is saved back as it came, never taken away unasked.
    @ObservationIgnored var keepsUnreadRule = false
    /// The hours of a timed event while All day is on, to come back to.
    @ObservationIgnored var timedHours: (start: EventTime, end: EventTime)?
    @ObservationIgnored private var zoneChosen = false
    /// The people the owner knows, for the suggestions.
    @ObservationIgnored var known: [OutwrightClient.MailAddress] = []

    static let defaultReminder = 15
    /// A new event's length, as Outlook gives it.
    static let defaultMinutes = 30

    init(
        app: AppModel, editing: EventRequest?, day: Date?, start: Date? = nil, scope: EventScope = .event,
        calendar phone: Calendar = .autoupdatingCurrent, now: () -> Date = Date.init
    ) {
        self.app = app
        self.editing = editing
        self.scope = scope
        self.phone = phone
        let fresh = Self.fresh(day: day, start: start, now: now(), phone: phone)
        opened = fresh
        details = fresh
        people = []
        zoneStorage = phone.timeZone
    }

    /// A new event: at the time given, or at the next half hour on the day (today when none), half an
    /// hour long, in the phone's zone.
    private static func fresh(day: Date?, start given: Date?, now: Date, phone: Calendar) -> EventForm {
        let start = given ?? nextHalfHour(day: day, now: now, phone: phone)
        let zone = phone.timeZone
        let end = start.addingTimeInterval(Double(defaultMinutes) * 60)
        return EventForm(
            start: .zoned(EditorTimes.clock(start, in: zone), zone: zone.identifier),
            end: .zoned(EditorTimes.clock(end, in: zone), zone: zone.identifier),
            reminder: defaultReminder)
    }

    /// The next half hour on the clock, on the day (today when none); a time on the half hour is itself.
    private static func nextHalfHour(day: Date?, now: Date, phone: Calendar) -> Date {
        let clock = phone.dateComponents([.hour, .minute, .second], from: now)
        let minutes = (clock.hour ?? 0) * 60 + (clock.minute ?? 0)
        let late = minutes % 30 > 0 || (clock.second ?? 0) > 0
        let slot = (minutes / 30 + (late ? 1 : 0)) * 30
        let base = phone.startOfDay(for: day ?? now)
        // After 23:30 the next half hour is midnight, the start of the next day.
        guard slot < 24 * 60 else { return phone.date(byAdding: .day, value: 1, to: base) ?? base }
        return phone.date(bySettingHour: slot / 60, minute: slot % 60, second: 0, of: base) ?? base
    }

    static func zone(of time: EventTime) -> TimeZone? {
        guard case let .zoned(_, tzid) = time else { return nil }
        return EditorTimes.zoneNamed(tzid)
    }

    static func same(_ email: String, _ other: String?) -> Bool {
        guard let other else { return false }
        return email.lowercased() == other.lowercased()
    }

}

extension EventEditorModel {
    // MARK: What the sheet shows

    /// The calendar and its account, for showing where the event goes.
    var chosen: (account: ComposeAccount, calendar: CalendarRow)? {
        for group in writableCalendars {
            if let found = group.calendars.first(where: { $0.id == calendar }) { return (group.account, found) }
        }
        return nil
    }

    var isNew: Bool { editing == nil }

    /// The extra addresses of the chosen calendar's account a new meeting in it can be organised
    /// from, as the engine says (none where its server sends only from the account's own).
    var organizers: [String] { chosen?.calendar.organizers ?? [] }

    /// A new meeting with guests whose account has extra addresses offers the choice of organiser.
    var offersOrganizer: Bool { isNew && !people.isEmpty && !organizers.isEmpty }

    /// The extra address the meeting goes out from, when still one of the chosen account's.
    var chosenOrganizer: String? {
        guard offersOrganizer, !organizer.isEmpty else { return nil }
        return organizers.first { $0.caseInsensitiveCompare(organizer) == .orderedSame }
    }

    /// Something has been typed, chosen or removed since the editor opened.
    var hasChanges: Bool {
        details != opened || rule != openedRule || people.map { $0.email.lowercased() } != openedPeople
            || !typing.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// A repeating event edited as a whole: the repeat row is shown.
    var editsRule: Bool { scope == .event }

    var canSave: Bool { calendar != nil && !endsBeforeStart && !isOverLimits && !isSaving }

    /// What the engine is asked whether the calendar holds: the calendar, the rule and its start.
    var ruleCheck: String {
        guard scope == .event, let rule = savedRule, let calendar else { return "" }
        return calendar + "|" + (rule.json ?? "") + "|" + EventEditorModel.editTime(details.start).text
    }

    /// Asks the engine whether the calendar can hold the repeat to save (a Microsoft 365 calendar
    /// holds only what Graph's patterns say).
    func checkRule() async {
        guard scope == .event, let rule = savedRule, let calendar else {
            isOverLimits = false
            return
        }
        let start = Self.editTime(details.start)
        let holds = await app.onEngine { client throws(ClientError) in
            try await client.ruleHolds(calendar: calendar, rule: rule, start: start)
        }
        isOverLimits = holds == false
    }

    /// Saving changes the times or the rule of a series that has exceptions, which the change drops:
    /// the editor warns first.
    var dropsOverrides: Bool {
        guard scope == .event, hasExceptions else { return false }
        return details.start != opened.start || details.end != opened.end || savedRule != openedRule
    }

    /// The event keeps a rule the repeat picker cannot show.
    var hasCustomRule: Bool {
        RepeatChoice.of(openedRule, start: instant(opened.start), phone: phone) == .custom
    }

    /// The rule to save. A rule the picker shows stays that choice when the start moves to another
    /// weekday or date: "every week" on Tuesdays moved to a Wednesday repeats on Wednesdays. A rule the
    /// picker cannot show is kept as it is.
    var savedRule: RecurrenceRule? {
        guard let rule, rule == openedRule else { return rule }
        let was = RepeatChoice.of(rule, start: instant(opened.start), phone: phone)
        guard was != .custom, was != .never else { return rule }
        return RepeatChoice.of(rule, start: start, phone: phone) == was ? rule : was.rule
    }

    var repeatChoice: RepeatChoice {
        get { RepeatChoice.of(savedRule, start: start, phone: phone) }
        set {
            if newValue == .custom {
                if hasCustomRule { rule = openedRule }
            } else {
                rule = newValue.rule
            }
            startOnRuleDay()
        }
    }

    var endsBeforeStart: Bool { end < start }

    /// People whose name or address starts with `prefix` (at a word), not those already invited.
    func suggestions(for prefix: String) -> [Address] {
        let wanted = prefix.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return [] }
        let taken = Set(people.map { $0.email.lowercased() })
        return known.filter { person in
            !taken.contains(person.email.lowercased())
                && PeopleIndex.matches(name: person.name, email: person.email, wanted)
        }.prefix(8).map { Address(name: $0.name, email: $0.email) }
    }
}

extension EventEditorModel {
    // MARK: Times

    /// The zone the hours are in; changing it keeps the hours shown and moves the event.
    var zone: TimeZone {
        get { zoneStorage }
        set {
            guard newValue != zoneStorage else { return }
            let old = zoneStorage
            zoneStorage = newValue
            zoneChosen = true
            guard !isAllDay else { return }
            details.start = rezoned(details.start, from: old)
            details.end = rezoned(details.end, from: old)
        }
    }

    private func rezoned(_ time: EventTime, from old: TimeZone) -> EventTime {
        let wall = switch time {
        case .utc(let date): EditorTimes.clock(date, in: old)
        default: EditorTimes.wall(time)
        }
        return .zoned(wall, zone: zoneStorage.identifier)
    }

    /// The zone the date pickers read: the event's for hours, the phone's for days.
    var pickerZone: TimeZone { isAllDay ? phone.timeZone : zoneStorage }

    var isAllDay: Bool {
        get {
            if case .date = details.start { return true }
            return false
        }
        set {
            guard newValue != isAllDay else { return }
            if newValue { makeAllDay() } else { makeTimed() }
            if isNew, details.reminder == (newValue ? Self.defaultReminder : nil) {
                details.reminder = newValue ? nil : Self.defaultReminder
            }
        }
    }

    /// Back to hours: the ones it had on its first day, else 9 to 10.
    private func makeTimed() {
        let day = EditorTimes.wall(details.start)
        var startWall = DateComponents(year: day.year, month: day.month, day: day.day, hour: 9, minute: 0, second: 0)
        var length = 3_600
        if let hours = timedHours {
            let wall = EditorTimes.wall(hours.start)
            startWall.hour = wall.hour
            startWall.minute = wall.minute
            length = max(EditorTimes.distance(from: hours.start, to: hours.end) ?? 3_600, 0)
        }
        let start = Date.zonedStart(startWall, zoneStorage)
        details.start = .zoned(EditorTimes.clock(start, in: zoneStorage), zone: zoneStorage.identifier)
        details.end = .zoned(
            EditorTimes.clock(start.addingTimeInterval(TimeInterval(length)), in: zoneStorage),
            zone: zoneStorage.identifier)
    }

    /// The start; moving it keeps the length. A custom repeat keeps its pattern from the new start:
    /// "the second Tuesday" moved to the 18th is "the third Wednesday".
    var start: Date {
        get { instant(details.start) }
        set {
            let length = end.timeIntervalSince(start)
            let days = phone.dateComponents([.day], from: start, to: end).day ?? 0
            let pattern = editsRule && repeatChoice == .custom ? customRepeat : nil
            if !movingForRule { ruleAnchor = nil }
            details.start = time(newValue)
            if let pattern { rule = pattern.rule(startTime: details.start, start: newValue, phone: phone) }
            if isAllDay {
                details.end = time(phone.date(byAdding: .day, value: max(days, 0) + 1, to: newValue) ?? newValue)
            } else {
                details.end = time(newValue.addingTimeInterval(max(length, 0)))
            }
        }
    }

    /// The end; for an all-day event its last day (stored as the day after).
    var end: Date {
        get {
            let stored = instant(details.end)
            guard isAllDay else { return stored }
            return phone.date(byAdding: .day, value: -1, to: stored) ?? stored
        }
        set {
            let last = isAllDay ? (phone.date(byAdding: .day, value: 1, to: newValue) ?? newValue) : newValue
            details.end = time(last)
        }
    }

    /// "1 h 30 min", "2 days".
    var durationText: String {
        let formatter = DateComponentsFormatter()
        formatter.calendar = phone
        formatter.unitsStyle = .abbreviated
        if isAllDay {
            formatter.allowedUnits = [.day]
            let days = (phone.dateComponents([.day], from: start, to: end).day ?? 0) + 1
            return formatter.string(from: DateComponents(day: max(days, 1))) ?? ""
        }
        formatter.allowedUnits = [.day, .hour, .minute]
        return formatter.string(from: max(end.timeIntervalSince(start), 0)) ?? ""
    }

    func instant(_ time: EventTime) -> Date {
        time.instant(in: phone.timeZone) ?? Date(timeIntervalSince1970: 0)
    }

    /// A picked date as the kind of time the event has: a day when all day; else the hours in the zone,
    /// kept floating or UTC as stored until the owner chooses a zone.
    private func time(_ date: Date) -> EventTime {
        if isAllDay { return EditorTimes.make(like: details.start, at: date, phone: phone) }
        switch details.start {
        case .floating where !zoneChosen, .utc where !zoneChosen:
            return EditorTimes.make(like: details.start, at: date, phone: phone)
        default:
            return .zoned(EditorTimes.clock(date, in: zoneStorage), zone: zoneStorage.identifier)
        }
    }
}

extension Date {
    /// The instant of a wall time in a zone.
    fileprivate static func zonedStart(_ wall: DateComponents, _ zone: TimeZone) -> Date {
        ProlepticClock.instant(wall, in: zone) ?? Date(timeIntervalSince1970: 0)
    }
}
