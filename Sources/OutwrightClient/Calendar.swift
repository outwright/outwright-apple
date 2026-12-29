// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// A calendar as `calendar.list` answers it (protocol.md, Calendar).
public struct CalendarRow: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    public var account: String?
    public var name: String
    /// `#RRGGBB`.
    public var color: String
    public var readOnly: Bool
    public var isDefault: Bool
    public var subscribed: Bool
    /// Why a subscribed calendar's last fetch failed (`unreachable`, `unshared`, …); nil when it went
    /// through.
    public var failure: String?
    /// How many of its events the server gave that could not be read.
    public var refused: Int
    /// A subscribed calendar's address's host, and when it was last fetched.
    public var host: String?
    public var fetchedAt: Date?
    /// The account's extra addresses a new meeting in it can be organised from; empty where its
    /// server sends invitations only from the account's own address.
    public var organizers: [String] = []

    public init(
        id: String, account: String? = nil, name: String = "", color: String = "#8A8F98", readOnly: Bool = false,
        isDefault: Bool = false, subscribed: Bool = false, failure: String? = nil, refused: Int = 0,
        organizers: [String] = []
    ) {
        self.organizers = organizers
        self.id = id
        self.account = account
        self.name = name
        self.color = color
        self.readOnly = readOnly
        self.isDefault = isDefault
        self.subscribed = subscribed
        self.failure = failure
        self.refused = refused
    }

    enum CodingKeys: String, CodingKey {
        case id, account, name, color, subscribed, failure, refused, host, organizers
        case readOnly = "read_only", isDefault = "default", fetchedAt = "fetched_at"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.decode(String.self, forKey: .id)
        account = try row.decodeIfPresent(String.self, forKey: .account)
        name = try row.decodeIfPresent(String.self, forKey: .name) ?? ""
        color = try row.decodeIfPresent(String.self, forKey: .color) ?? "#8A8F98"
        readOnly = try row.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        isDefault = try row.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        subscribed = try row.decodeIfPresent(Bool.self, forKey: .subscribed) ?? false
        failure = try row.decodeIfPresent(String.self, forKey: .failure).flatMap { $0.isEmpty ? nil : $0 }
        refused = max(0, try row.decodeIfPresent(Int.self, forKey: .refused) ?? 0)
        host = try row.decodeIfPresent(String.self, forKey: .host).flatMap { $0.isEmpty ? nil : $0 }
        fetchedAt = try row.decodeIfPresent(String.self, forKey: .fetchedAt).flatMap(EngineDate.parse)
        organizers = (try? row.decodeIfPresent([String].self, forKey: .organizers)) ?? []
    }

    /// Why the last fetch failed, as this client knows the reasons.
    public var feedFailure: FeedFailure? {
        failure.map { FeedFailure(rawValue: $0) ?? .server }
    }

    /// The colour as 0xRRGGBB; nil for text that is none.
    public var rgb: Int? {
        guard color.hasPrefix("#"), color.count == 7 else { return nil }
        return Int(color.dropFirst(), radix: 16)
    }
}

/// Why a subscribed calendar's fetch failed (protocol.md, Calendar).
public enum FeedFailure: String, Sendable, Equatable {
    case unreachable, unshared, unpublished, notCalendar, tooLarge, server, noAddress
}

/// A guest of a meeting and their answer.
public struct EventAttendee: Sendable, Equatable, Decodable {
    public var name: String?
    public var email: String
    /// `needsAction`, `accepted`, `tentative`, `declined` or `delegated`.
    public var response: String
    /// The server's text (`REQ-PARTICIPANT`, …).
    public var role: String

    public init(name: String? = nil, email: String, response: String = "needsAction", role: String = "") {
        self.name = name
        self.email = email
        self.response = response
        self.role = role
    }

    enum CodingKeys: String, CodingKey { case name, email, response, role }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        name = try row.decodeIfPresent(String.self, forKey: .name).flatMap { $0.isEmpty ? nil : $0 }
        email = try row.decodeIfPresent(String.self, forKey: .email) ?? ""
        response = try row.decodeIfPresent(String.self, forKey: .response) ?? "needsAction"
        role = try row.decodeIfPresent(String.self, forKey: .role) ?? ""
    }
}

/// One occurrence of an event, as the calendar commands answer it (protocol.md, An event).
public struct CalendarEventRow: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    public var calendar: String
    public var account: String?
    /// Names one occurrence of a series for the commands that take one, sent back as it came.
    public var occurrence: String?
    /// For an all-day event, its first day's start in UTC; `end` its last day's.
    public var start: Date
    public var end: Date
    public var allDay: Bool
    /// An all-day event's first and last days (`2026-11-20`).
    public var startDay: String?
    public var endDay: String?
    public var title: String
    public var place: String
    public var series: Bool
    /// `confirmed`, `tentative` or `cancelled`.
    public var status: String
    /// `busy`, `free`, `tentative` or `away`.
    public var showAs: String
    public var invitation: Bool
    public var response: String?
    public var editable: Bool
    public var organizer: MailAddress?
    public var attendees: [EventAttendee]
    /// The owner's reminder, in minutes before the start.
    public var reminder: Int?
    // What `calendar.event` gives beside a list's row: the details sheet's.
    public var notes = ""
    /// The link that joins the online meeting, from the event's own data (an https link); nil for none.
    public var join: URL?
    public var isPrivate = false
    public var attendeesMore = 0
    /// The series' RRULE value, when it repeats by a rule.
    public var rule: String?
    /// The same rule in parts; nil for one this app can't read.
    public var ruleParts: RecurrenceRule?
    /// The zone the start is written in and its offset from UTC at the start, in seconds.
    public var zone: String?
    public var zoneOffset: Int?
    /// How many of the owner's changes a conflict holds; 0 without one.
    public var conflict = 0
    public var changeFailed = false
    public var replyFailed = false
    public var replySentByServer = false
    public var canAnswer = false
    public var canRemove = false
    public var canWithholdReply = false
    /// On the owner's meeting, the guests' current proposals of a new time; on an invitation, the
    /// new time the owner proposed (`calendar.propose`).
    public var proposals: [EventProposal] = []
    public var ownProposal: EventProposal?
    /// `calendar.propose` is for the owner; `calendar.forward` is; a forward carries the owner's note.
    public var canPropose = false
    public var canForward = false
    public var forwardNote = false

    public init(
        id: String, calendar: String, account: String? = nil, occurrence: String? = nil, start: Date, end: Date,
        allDay: Bool = false, title: String = "", place: String = "", series: Bool = false,
        status: String = "confirmed", showAs: String = "busy", invitation: Bool = false, response: String? = nil,
        editable: Bool = false, organizer: MailAddress? = nil, attendees: [EventAttendee] = [], reminder: Int? = nil
    ) {
        self.id = id
        self.calendar = calendar
        self.account = account
        self.occurrence = occurrence
        self.start = start
        self.end = end
        self.allDay = allDay
        self.title = title
        self.place = place
        self.series = series
        self.status = status
        self.showAs = showAs
        self.invitation = invitation
        self.response = response
        self.editable = editable
        self.organizer = organizer
        self.attendees = attendees
        self.reminder = reminder
    }

    enum CodingKeys: String, CodingKey {
        case id, calendar, account, occurrence, start, end, title, place, series, status, invitation, response
        case editable, organizer, attendees, reminder, notes, join, rule, zone, conflict, ruleParts = "rule_parts"
        case allDay = "all_day", showAs = "show_as", isPrivate = "private", attendeesMore = "attendees_more"
        case zoneOffset = "zone_offset", changeFailed = "change_failed", replyFailed = "reply_failed"
        case replySentByServer = "reply_sent_by_server", canAnswer = "can_answer", canRemove = "can_remove"
        case canWithholdReply = "can_withhold_reply", proposals, ownProposal = "own_proposal"
        case canPropose = "can_propose", canForward = "can_forward", forwardNote = "forward_note"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.decode(String.self, forKey: .id)
        calendar = try row.decodeIfPresent(String.self, forKey: .calendar) ?? ""
        account = try row.decodeIfPresent(String.self, forKey: .account)
        occurrence = try row.decodeIfPresent(String.self, forKey: .occurrence).flatMap { $0.isEmpty ? nil : $0 }
        allDay = try row.decodeIfPresent(Bool.self, forKey: .allDay) ?? false
        let startText = try row.decodeIfPresent(String.self, forKey: .start) ?? ""
        let endText = try row.decodeIfPresent(String.self, forKey: .end) ?? startText
        if allDay {
            startDay = startText
            endDay = endText
            start = Self.day(startText) ?? .distantPast
            end = Self.day(endText) ?? start
        } else {
            start = EngineDate.parse(startText) ?? .distantPast
            end = EngineDate.parse(endText) ?? start
        }
        title = try row.decodeIfPresent(String.self, forKey: .title) ?? ""
        place = try row.decodeIfPresent(String.self, forKey: .place) ?? ""
        series = try row.decodeIfPresent(Bool.self, forKey: .series) ?? false
        status = try row.decodeIfPresent(String.self, forKey: .status) ?? "confirmed"
        showAs = try row.decodeIfPresent(String.self, forKey: .showAs) ?? "busy"
        invitation = try row.decodeIfPresent(Bool.self, forKey: .invitation) ?? false
        response = try row.decodeIfPresent(String.self, forKey: .response)
        editable = try row.decodeIfPresent(Bool.self, forKey: .editable) ?? false
        organizer = try row.decodeIfPresent(MailAddress.self, forKey: .organizer)
        attendees = try row.decodeIfPresent([EventAttendee].self, forKey: .attendees) ?? []
        reminder = try row.decodeIfPresent(Int.self, forKey: .reminder)
        try decodeDetails(row)
        try decodeProposals(row)
    }

    /// A meeting link as kept: https with a host and no credentials; nil for anything else.
    static func joinLink(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", url.host() != nil,
            url.user() == nil, url.password() == nil
        else { return nil }
        return url
    }

    private mutating func decodeDetails(_ row: KeyedDecodingContainer<CodingKeys>) throws {
        notes = try row.decodeIfPresent(String.self, forKey: .notes) ?? ""
        join = try row.decodeIfPresent(String.self, forKey: .join).flatMap(Self.joinLink)
        isPrivate = try row.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        attendeesMore = max(0, try row.decodeIfPresent(Int.self, forKey: .attendeesMore) ?? 0)
        rule = try row.decodeIfPresent(String.self, forKey: .rule).flatMap { $0.isEmpty ? nil : $0 }
        ruleParts = (try? row.decodeIfPresent(RecurrenceRule.self, forKey: .ruleParts)) ?? nil
        zone = try row.decodeIfPresent(String.self, forKey: .zone).flatMap { $0.isEmpty ? nil : $0 }
        zoneOffset = try row.decodeIfPresent(Int.self, forKey: .zoneOffset)
        conflict = max(0, try row.decodeIfPresent(Int.self, forKey: .conflict) ?? 0)
        changeFailed = try row.decodeIfPresent(Bool.self, forKey: .changeFailed) ?? false
        replyFailed = try row.decodeIfPresent(Bool.self, forKey: .replyFailed) ?? false
        replySentByServer = try row.decodeIfPresent(Bool.self, forKey: .replySentByServer) ?? false
        canAnswer = try row.decodeIfPresent(Bool.self, forKey: .canAnswer) ?? false
        canRemove = try row.decodeIfPresent(Bool.self, forKey: .canRemove) ?? false
        canWithholdReply = try row.decodeIfPresent(Bool.self, forKey: .canWithholdReply) ?? false
    }

    /// A day (`2026-11-20`) at its start in UTC.
    static func day(_ text: String) -> Date? {
        try? Date(text, strategy: Date.ISO8601FormatStyle().year().month().day())
    }

    public var isCancelled: Bool { status == "cancelled" }
}

/// The invitation a message carries, as `calendar.invitation` answers it for the meeting card.
public struct MailInvitation: Sendable, Equatable, Decodable {
    public enum Method: String, Sendable, Equatable {
        /// A guest's proposal of a new time; the organiser's refusal of the owner's.
        case request, add, cancel, reply, counter, declinecounter, unknown
    }

    public var method: Method
    public var shown: Bool
    public var outdated: Bool
    public var update: Bool
    public var timeMoved: Bool?
    /// A REPLY's answer: who answered, and how.
    public var replyEmail: String?
    public var replyResponse: String?
    /// A COUNTER's proposal while it is current; nil once it is not (or for any other method).
    public var proposal: EventProposal?
    /// For a request one of the meeting's guests passed on, that guest's address.
    public var forwardedBy: String?
    public var title: String
    public var event: CalendarEventRow?
    public var forOccurrence: Bool
    /// The zone the meeting's start is written in, and its offset from UTC at the start.
    public var zone: String?
    public var zoneOffset: Int?
    public var canAnswer: Bool
    public var canRemove: Bool
    public var canWithholdReply: Bool
    public var replyFailed: Bool
    public var replySentByServer: Bool

    public init(
        method: Method, shown: Bool = true, outdated: Bool = false, update: Bool = false, timeMoved: Bool? = nil,
        replyEmail: String? = nil, replyResponse: String? = nil, title: String = "", event: CalendarEventRow? = nil,
        forOccurrence: Bool = false, zone: String? = nil, zoneOffset: Int? = nil, canAnswer: Bool = false,
        canRemove: Bool = false, canWithholdReply: Bool = false, replyFailed: Bool = false,
        replySentByServer: Bool = false, proposal: EventProposal? = nil, forwardedBy: String? = nil
    ) {
        self.proposal = proposal
        self.forwardedBy = forwardedBy
        self.method = method
        self.shown = shown
        self.outdated = outdated
        self.update = update
        self.timeMoved = timeMoved
        self.replyEmail = replyEmail
        self.replyResponse = replyResponse
        self.title = title
        self.event = event
        self.forOccurrence = forOccurrence
        self.zone = zone
        self.zoneOffset = zoneOffset
        self.canAnswer = canAnswer
        self.canRemove = canRemove
        self.canWithholdReply = canWithholdReply
        self.replyFailed = replyFailed
        self.replySentByServer = replySentByServer
    }

    enum CodingKeys: String, CodingKey {
        case method, shown, outdated, update, reply, title, event, zone, proposal
        case timeMoved = "time_moved", forOccurrence = "for_occurrence", zoneOffset = "zone_offset"
        case canAnswer = "can_answer", canRemove = "can_remove", canWithholdReply = "can_withhold_reply"
        case replyFailed = "reply_failed", replySentByServer = "reply_sent_by_server", forwardedBy = "forwarded_by"
    }

    private struct Reply: Decodable {
        let email: String?
        let response: String?
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        method = Method(rawValue: try row.decodeIfPresent(String.self, forKey: .method) ?? "") ?? .unknown
        shown = try row.decodeIfPresent(Bool.self, forKey: .shown) ?? false
        outdated = try row.decodeIfPresent(Bool.self, forKey: .outdated) ?? false
        update = try row.decodeIfPresent(Bool.self, forKey: .update) ?? false
        timeMoved = try row.decodeIfPresent(Bool.self, forKey: .timeMoved)
        let reply = try row.decodeIfPresent(Reply.self, forKey: .reply)
        replyEmail = reply?.email
        replyResponse = reply?.response
        title = try row.decodeIfPresent(String.self, forKey: .title) ?? ""
        event = try row.decodeIfPresent(CalendarEventRow.self, forKey: .event)
        forOccurrence = try row.decodeIfPresent(Bool.self, forKey: .forOccurrence) ?? false
        zone = try row.decodeIfPresent(String.self, forKey: .zone)
        zoneOffset = try row.decodeIfPresent(Int.self, forKey: .zoneOffset)
        canAnswer = try row.decodeIfPresent(Bool.self, forKey: .canAnswer) ?? false
        canRemove = try row.decodeIfPresent(Bool.self, forKey: .canRemove) ?? false
        canWithholdReply = try row.decodeIfPresent(Bool.self, forKey: .canWithholdReply) ?? false
        replyFailed = try row.decodeIfPresent(Bool.self, forKey: .replyFailed) ?? false
        replySentByServer = try row.decodeIfPresent(Bool.self, forKey: .replySentByServer) ?? false
        proposal = Self.proposal(row)
        forwardedBy = try row.decodeIfPresent(String.self, forKey: .forwardedBy)
    }
}

/// The owner's answer to an invitation.
public enum InvitationAnswer: String, Sendable, Equatable {
    case accept, tentative, decline
}
