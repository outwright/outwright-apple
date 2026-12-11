// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// What a change of a repeating event is for: the whole event, or one occurrence of it (by the
/// token a list gave).
public enum EventScope: Sendable, Equatable, Hashable {
    case event
    case occurrence(String)

    /// The occurrence's token; nil for the whole event.
    public var occurrence: String? {
        if case let .occurrence(token) = self { return token }
        return nil
    }
}

/// An edit time (protocol.md, Calendar): a day, a floating time, a time in UTC, or a time in a zone
/// (RFC 9557's `[Zone]` suffix). The wall parts are the year to the second.
public enum EditTime: Sendable, Equatable, Hashable {
    case day(year: Int, month: Int, day: Int)
    case floating(DateComponents)
    case utc(Date)
    case zoned(DateComponents, zone: String)

    /// The longest zone name read.
    static let zoneLimit = 255

    /// The time as the engine writes it; nil for text that is none.
    public init?(text: String) {
        guard text.utf8.count <= 64 + Self.zoneLimit, let (rest, zone) = Self.zoneSuffix(Substring(text)) else {
            return nil
        }
        let isUTC = zone == nil && rest.hasSuffix("Z")
        let parts = (isUTC ? rest.dropLast() : rest).split(separator: "T", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2, let date = Self.numbers(parts[0], "-"), date.count == 3,
            (1...9_999).contains(date[0]), (1...12).contains(date[1]), (1...31).contains(date[2])
        else { return nil }
        guard parts.count == 2 else {
            guard zone == nil, !isUTC else { return nil }
            self = .day(year: date[0], month: date[1], day: date[2])
            return
        }
        guard let wall = Self.wall(date, parts[1]) else { return nil }
        if let zone {
            self = .zoned(wall, zone: zone)
        } else if isUTC {
            guard let instant = Self.utcCalendar.date(from: wall) else { return nil }
            self = .utc(instant)
        } else {
            self = .floating(wall)
        }
    }

    /// The text before a `[Zone]` suffix and the zone; nil for a suffix that is none.
    private static func zoneSuffix(_ text: Substring) -> (Substring, String?)? {
        guard text.hasSuffix("]"), let open = text.lastIndex(of: "[") else { return (text, nil) }
        let name = text[text.index(after: open)..<text.index(before: text.endIndex)]
        guard !name.isEmpty, name.utf8.count <= zoneLimit,
            !name.contains(where: { $0.isNewline || $0 == "[" || $0 == "]" })
        else { return nil }
        return (text[..<open], String(name))
    }

    /// A day's wall time at `HH:MM:SS`; nil for a clock that is none.
    private static func wall(_ date: [Int], _ clockText: Substring) -> DateComponents? {
        guard let clock = numbers(clockText, ":"), clock.count == 3, (0...23).contains(clock[0]),
            (0...59).contains(clock[1]), (0...60).contains(clock[2])
        else { return nil }
        return DateComponents(
            year: date[0], month: date[1], day: date[2], hour: clock[0], minute: clock[1], second: clock[2])
    }

    /// The time as the engine reads it.
    public var text: String {
        switch self {
        case let .day(year, month, day): Self.date(year, month, day)
        case let .floating(wall): Self.wall(wall)
        case let .utc(instant):
            Self.wall(Self.utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: instant))
                + "Z"
        case let .zoned(wall, zone): Self.wall(wall) + "[" + zone + "]"
        }
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static func numbers(_ text: Substring, _ separator: Character) -> [Int]? {
        let parts = text.split(separator: separator, omittingEmptySubsequences: false)
        var found: [Int] = []
        for part in parts {
            guard (1...4).contains(part.count), part.allSatisfy(\.isASCII), let number = Int(part) else { return nil }
            found.append(number)
        }
        return found
    }

    private static func pad(_ number: Int, _ width: Int) -> String {
        let digits = String(max(number, 0))
        return String(repeating: "0", count: max(width - digits.count, 0)) + digits
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int) -> String {
        pad(year, 4) + "-" + pad(month, 2) + "-" + pad(day, 2)
    }

    private static func wall(_ wall: DateComponents) -> String {
        date(wall.year ?? 1970, wall.month ?? 1, wall.day ?? 1) + "T" + pad(wall.hour ?? 0, 2) + ":"
            + pad(wall.minute ?? 0, 2) + ":" + pad(wall.second ?? 0, 2)
    }
}

/// What the editor opens with (`calendar.edit`): the fields of the occurrence or of the whole series,
/// with the opened occurrence's times.
public struct EventEditing: Sendable, Equatable, Decodable {
    public var calendar: String
    public var account: String?
    public var title: String
    public var place: String
    public var notes: String
    public var start: EditTime
    /// For an all-day event, its last day.
    public var end: EditTime
    public var reminder: Int?
    public var showAs: String
    public var isPrivate: Bool
    public var organizer: MailAddress?
    public var attendees: [EventAttendee]
    /// How many guests there are beyond those listed (the engine lists 100).
    public var attendeesMore: Int
    /// The series' RRULE value; nil when it repeats by dates alone, or not at all.
    public var rule: String?
    /// The same rule in parts, as the engine read it; nil without a rule, or for one this app can't
    /// read (a frequency it does not know), which is then saved back as `rule`.
    public var ruleParts: RecurrenceRule?
    public var series: Bool
    /// A change of the series' times or rule drops its changed and removed occurrences.
    public var exceptions: Bool
    /// The IANA name of the zone the start is in, as the engine resolved its TZID; nil for a time in
    /// no zone, or in one only its calendar object defines.
    public var zone: String?

    public init(
        calendar: String, account: String? = nil, title: String = "", place: String = "", notes: String = "",
        start: EditTime, end: EditTime, reminder: Int? = nil, showAs: String = "busy", isPrivate: Bool = false,
        organizer: MailAddress? = nil, attendees: [EventAttendee] = [], attendeesMore: Int = 0, rule: String? = nil,
        ruleParts: RecurrenceRule? = nil, series: Bool = false, exceptions: Bool = false, zone: String? = nil
    ) {
        self.calendar = calendar
        self.account = account
        self.title = title
        self.place = place
        self.notes = notes
        self.start = start
        self.end = end
        self.reminder = reminder
        self.showAs = showAs
        self.isPrivate = isPrivate
        self.organizer = organizer
        self.attendees = attendees
        self.attendeesMore = attendeesMore
        self.rule = rule
        self.ruleParts = ruleParts
        self.series = series
        self.exceptions = exceptions
        self.zone = zone
    }

    enum CodingKeys: String, CodingKey {
        case calendar, account, title, place, notes, start, end, reminder, organizer, attendees, rule, series
        case exceptions, zone
        case showAs = "show_as", isPrivate = "private", attendeesMore = "attendees_more", ruleParts = "rule_parts"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        calendar = try row.decodeIfPresent(String.self, forKey: .calendar) ?? ""
        account = try row.decodeIfPresent(String.self, forKey: .account)
        title = try row.decodeIfPresent(String.self, forKey: .title) ?? ""
        place = try row.decodeIfPresent(String.self, forKey: .place) ?? ""
        notes = try row.decodeIfPresent(String.self, forKey: .notes) ?? ""
        guard let start = EditTime(text: try row.decode(String.self, forKey: .start)),
            let end = EditTime(text: try row.decode(String.self, forKey: .end))
        else {
            throw DecodingError.dataCorruptedError(forKey: .start, in: row, debugDescription: "no edit time")
        }
        self.start = start
        self.end = end
        reminder = try row.decodeIfPresent(Int.self, forKey: .reminder)
        showAs = try row.decodeIfPresent(String.self, forKey: .showAs) ?? "busy"
        isPrivate = try row.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        organizer = try row.decodeIfPresent(MailAddress.self, forKey: .organizer)
        attendees = try row.decodeIfPresent([EventAttendee].self, forKey: .attendees) ?? []
        attendeesMore = max(0, try row.decodeIfPresent(Int.self, forKey: .attendeesMore) ?? 0)
        rule = try row.decodeIfPresent(String.self, forKey: .rule).flatMap { $0.isEmpty ? nil : $0 }
        ruleParts = (try? row.decodeIfPresent(RecurrenceRule.self, forKey: .ruleParts)) ?? nil
        series = try row.decodeIfPresent(Bool.self, forKey: .series) ?? false
        exceptions = try row.decodeIfPresent(Bool.self, forKey: .exceptions) ?? false
        zone = try row.decodeIfPresent(String.self, forKey: .zone).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// What the editor saves (`calendar.save`): a new event, one occurrence, or the whole series.
public struct EventSave: Sendable, Equatable {
    /// nil for a new event.
    public var id: String?
    /// The occurrence the editor opened.
    public var occurrence: String?
    /// The whole series rather than the occurrence alone.
    public var wholeSeries: Bool
    /// A new event's calendar; nil for the default one.
    public var calendar: String?
    public var title: String
    public var place: String
    public var notes: String
    public var start: EditTime
    /// For an all-day event, its last day.
    public var end: EditTime
    public var reminder: Int?
    public var showAs: String
    public var isPrivate: Bool
    /// Everyone invited; nil leaves an event's guests as they are, changed only by `invite` and
    /// `uninvite` (an editor that did not list every guest never takes one off it did not show).
    public var guests: [MailAddress]?
    /// Guests to add and to take off, when `guests` is nil.
    public var invite: [MailAddress]
    public var uninvite: [MailAddress]
    /// The rule in parts, which the engine writes as the RRULE; nil for none.
    public var ruleParts: RecurrenceRule?
    /// The RRULE value as the engine gave it, saved back as it came when `ruleParts` is nil (a rule
    /// this app could not read); nil for none.
    public var rule: String?
    /// A new meeting's organiser: one of the account's extra addresses; nil for its own.
    public var from: String?

    public init(
        id: String? = nil, occurrence: String? = nil, wholeSeries: Bool = true, calendar: String? = nil,
        title: String = "", place: String = "", notes: String = "", start: EditTime, end: EditTime,
        reminder: Int? = nil, showAs: String = "busy", isPrivate: Bool = false, guests: [MailAddress]? = [],
        invite: [MailAddress] = [], uninvite: [MailAddress] = [], ruleParts: RecurrenceRule? = nil,
        rule: String? = nil
    ) {
        self.id = id
        self.occurrence = occurrence
        self.wholeSeries = wholeSeries
        self.calendar = calendar
        self.title = title
        self.place = place
        self.notes = notes
        self.start = start
        self.end = end
        self.reminder = reminder
        self.showAs = showAs
        self.isPrivate = isPrivate
        self.guests = guests
        self.invite = invite
        self.uninvite = uninvite
        self.ruleParts = ruleParts
        self.rule = rule
    }

    var params: [String: String] {
        var params = [
            "scope": wholeSeries ? "event" : "occurrence", "title": title, "place": place, "notes": notes,
            "start": start.text, "end": end.text, "show_as": showAs, "private": isPrivate ? "yes" : "no"
        ]
        if let id { params["id"] = id }
        if let occurrence { params["occurrence"] = occurrence }
        if let calendar { params["calendar"] = calendar }
        if let reminder { params["reminder"] = String(reminder) }
        if let guests {
            // Given empty on an event, every guest is taken off; a new event without guests has none.
            if !guests.isEmpty || id != nil { params["guests"] = EngineClient.guestList(guests) }
        } else {
            if !invite.isEmpty { params["invite"] = EngineClient.guestList(invite) }
            if !uninvite.isEmpty { params["uninvite"] = EngineClient.guestList(uninvite) }
        }
        if let parts = ruleParts?.json {
            params["rule_parts"] = parts
        } else if let rule {
            params["rule"] = rule
        }
        if let from, !from.isEmpty { params["from"] = from }
        return params
    }
}

/// What `subscriptions.preview` read of a published calendar: its name (its text) and its events.
public struct SubscriptionPreview: Sendable, Equatable, Decodable {
    public var name: String
    public var events: Int

    public init(name: String, events: Int) {
        self.name = name
        self.events = events
    }
}
