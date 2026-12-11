// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A BYDAY entry: a weekday, with an ordinal for "the second Monday" or "the last Friday".
public struct WeekdayNum: Sendable, Equatable, Hashable, Codable {
    /// ISO weekday: 1 = Monday ... 7 = Sunday.
    public var weekday: Int
    /// 0 for every such weekday; ±1...53 counts from the start or the end of the month or year.
    public var ordinal: Int

    public init(weekday: Int, ordinal: Int = 0) {
        self.weekday = weekday
        self.ordinal = ordinal
    }
}

/// A repeat in parts, as the engine reads and writes an RRULE (RFC 5545 §3.3.10, with RFC 7529's
/// RSCALE and SKIP): `calendar.edit`'s and `calendar.event`'s `rule_parts`, and what `calendar.save`
/// and `calendar.rule_check` take back. The engine reads and writes the rule's text and holds it to
/// its bounds; this is the value the app shows and changes.
public struct RecurrenceRule: Sendable, Equatable, Hashable {
    public enum Frequency: String, Sendable, Equatable, Hashable, Codable {
        case yearly = "YEARLY", monthly = "MONTHLY", weekly = "WEEKLY", daily = "DAILY", hourly = "HOURLY"
    }

    /// What RFC 7529's SKIP does with a date the month does not have, such as 31 April.
    public enum Skip: String, Sendable, Equatable, Hashable, Codable {
        case omit = "OMIT", backward = "BACKWARD", forward = "FORWARD"
    }

    public var freq: Frequency
    public var interval: Int
    public var count: Int?
    /// The last time the series may start: a day, or a time (UTC, floating or in a zone).
    public var until: EditTime?
    public var byDay: [WeekdayNum]
    public var byMonthDay: [Int]
    public var byMonth: [Int]
    public var bySetPos: [Int]
    public var byYearDay: [Int]
    public var byWeekNo: [Int]
    public var byHour: [Int]
    public var byMinute: [Int]
    public var bySecond: [Int]
    /// WKST as an ISO weekday, Monday when absent.
    public var weekStart: Int
    /// RFC 7529's calendar scale; nil when absent (Gregorian).
    public var rscale: String?
    /// RFC 7529's SKIP; nil when absent (OMIT).
    public var skip: Skip?
    /// Every other part as its text (`NAME=value`), kept by the engine as it came.
    public var otherParts: [String]

    public init(
        freq: Frequency, interval: Int = 1, count: Int? = nil, until: EditTime? = nil, byDay: [WeekdayNum] = [],
        byMonthDay: [Int] = [], byMonth: [Int] = [], bySetPos: [Int] = [], byYearDay: [Int] = [],
        byWeekNo: [Int] = [], byHour: [Int] = [], byMinute: [Int] = [], bySecond: [Int] = [], weekStart: Int = 1,
        rscale: String? = nil, skip: Skip? = nil, otherParts: [String] = []
    ) {
        self.freq = freq
        self.interval = interval
        self.count = count
        self.until = until
        self.byDay = byDay
        self.byMonthDay = byMonthDay
        self.byMonth = byMonth
        self.bySetPos = bySetPos
        self.byYearDay = byYearDay
        self.byWeekNo = byWeekNo
        self.byHour = byHour
        self.byMinute = byMinute
        self.bySecond = bySecond
        self.weekStart = weekStart
        self.rscale = rscale
        self.skip = skip
        self.otherParts = otherParts
    }

    /// The rule as `rule_parts` takes it: its JSON text, keys sorted so one rule is one text.
    public var json: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension RecurrenceRule: Codable {
    enum CodingKeys: String, CodingKey {
        case freq, interval, count, until, byDay, byMonthDay, byMonth, bySetPos, byYearDay, byWeekNo, byHour
        case byMinute, bySecond, weekStart, rscale, skip, otherParts
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        func list<T: Decodable>(_ key: CodingKeys) throws -> [T] {
            try row.decodeIfPresent([T].self, forKey: key) ?? []
        }
        // An UNTIL that names no time fails the rule: read as none, the series would never end.
        var until: EditTime?
        if let given = try row.decodeIfPresent(RuleTime.self, forKey: .until) {
            guard let time = given.time else {
                throw DecodingError.dataCorruptedError(
                    forKey: .until, in: row, debugDescription: "an UNTIL that is no time")
            }
            until = time
        }
        self.init(
            freq: try row.decode(Frequency.self, forKey: .freq),
            interval: try row.decodeIfPresent(Int.self, forKey: .interval) ?? 1,
            count: try row.decodeIfPresent(Int.self, forKey: .count),
            until: until,
            byDay: try list(.byDay), byMonthDay: try list(.byMonthDay), byMonth: try list(.byMonth),
            bySetPos: try list(.bySetPos), byYearDay: try list(.byYearDay), byWeekNo: try list(.byWeekNo),
            byHour: try list(.byHour), byMinute: try list(.byMinute), bySecond: try list(.bySecond),
            weekStart: try row.decodeIfPresent(Int.self, forKey: .weekStart) ?? 1,
            rscale: try row.decodeIfPresent(String.self, forKey: .rscale).flatMap { $0.isEmpty ? nil : $0 },
            skip: try? row.decodeIfPresent(Skip.self, forKey: .skip),
            otherParts: try list(.otherParts))
    }

    public func encode(to encoder: any Encoder) throws {
        var row = encoder.container(keyedBy: CodingKeys.self)
        try row.encode(freq, forKey: .freq)
        try row.encode(interval, forKey: .interval)
        try row.encodeIfPresent(count, forKey: .count)
        try row.encodeIfPresent(until.map(RuleTime.init), forKey: .until)
        let lists: [(CodingKeys, [Int])] = [
            (.byMonthDay, byMonthDay), (.byMonth, byMonth), (.bySetPos, bySetPos), (.byYearDay, byYearDay),
            (.byWeekNo, byWeekNo), (.byHour, byHour), (.byMinute, byMinute), (.bySecond, bySecond)
        ]
        for (key, values) in lists where !values.isEmpty { try row.encode(values, forKey: key) }
        if !byDay.isEmpty { try row.encode(byDay, forKey: .byDay) }
        try row.encode(weekStart, forKey: .weekStart)
        try row.encodeIfPresent(rscale, forKey: .rscale)
        try row.encodeIfPresent(skip, forKey: .skip)
        if !otherParts.isEmpty { try row.encode(otherParts, forKey: .otherParts) }
    }
}

/// UNTIL as the engine's event time: `{"kind", "wall", "zone", "utc"}`.
private struct RuleTime: Codable {
    struct Wall: Codable {
        var year: Int
        var month: Int
        var day: Int
        var hour: Int?
        var minute: Int?
        var second: Int?
    }

    var kind: String
    var wall: Wall?
    var zone: String?
    var utc: Int64?

    init(_ time: EditTime) {
        func walled(_ parts: DateComponents) -> Wall {
            Wall(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1, hour: parts.hour,
                minute: parts.minute, second: parts.second)
        }
        switch time {
        case let .day(year, month, day):
            kind = "date"
            wall = Wall(year: year, month: month, day: day)
        case let .floating(parts):
            kind = "floating"
            wall = walled(parts)
        case let .zoned(parts, name):
            kind = "zoned"
            wall = walled(parts)
            zone = name
        case let .utc(instant):
            kind = "utc"
            let seconds = instant.timeIntervalSince1970.rounded(.down)
            utc = seconds.isFinite ? Int64(exactly: seconds) : nil
        }
    }

    /// The time; nil for a kind or a wall that is none.
    var time: EditTime? {
        let parts = wall.map {
            DateComponents(year: $0.year, month: $0.month, day: $0.day, hour: $0.hour ?? 0, minute: $0.minute ?? 0,
                second: $0.second ?? 0)
        }
        switch kind {
        case "date": return wall.map { .day(year: $0.year, month: $0.month, day: $0.day) }
        case "floating": return parts.map { .floating($0) }
        case "zoned":
            guard let parts, let zone else { return nil }
            return .zoned(parts, zone: zone)
        case "utc": return utc.map { .utc(Date(timeIntervalSince1970: TimeInterval($0))) }
        default: return nil
        }
    }
}
