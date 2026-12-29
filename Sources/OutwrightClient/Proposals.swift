// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// A proposal of a new time for a meeting (protocol.md, An event): a guest's on the owner's meeting
/// (`guest`, `note`), or the owner's own on an invitation (`declined` once its organiser turned it
/// down). Its times are as an event's: for days (`allDay`), each day's start in UTC and `end` the
/// last day. Only the times and flags are trusted; the guest and the note are someone's text.
public struct EventProposal: Sendable, Equatable, Decodable {
    /// Who proposed it; nil for the owner's own.
    public var guest: String?
    /// The one occurrence it is for, as `calendar.event` names it; nil for the whole event.
    public var occurrence: String?
    public var start: Date
    public var end: Date
    public var allDay: Bool
    /// For days, the first and the last (`2026-11-20`).
    public var startDay: String?
    public var endDay: String?
    public var note: String
    public var declined: Bool

    public init(
        guest: String? = nil, occurrence: String? = nil, start: Date, end: Date, allDay: Bool = false,
        note: String = "", declined: Bool = false
    ) {
        self.guest = guest
        self.occurrence = occurrence
        self.start = start
        self.end = end
        self.allDay = allDay
        if allDay {
            startDay = Self.wire(start, allDay: true)
            endDay = Self.wire(end, allDay: true)
        }
        self.note = note
        self.declined = declined
    }

    enum CodingKeys: String, CodingKey { case guest, occurrence, start, end, note, declined }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        guest = try row.decodeIfPresent(String.self, forKey: .guest).flatMap { $0.isEmpty ? nil : $0 }
        occurrence = try row.decodeIfPresent(String.self, forKey: .occurrence).flatMap { $0.isEmpty ? nil : $0 }
        note = String((try row.decodeIfPresent(String.self, forKey: .note) ?? "").prefix(Self.maxNote))
        declined = try row.decodeIfPresent(Bool.self, forKey: .declined) ?? false
        let startText = try row.decode(String.self, forKey: .start)
        let endText = try row.decode(String.self, forKey: .end)
        // Days for an all-day time, as an event's; a time not read is no proposal.
        if startText.utf8.count == 10, endText.utf8.count == 10, let first = CalendarEventRow.day(startText),
            let last = CalendarEventRow.day(endText) {
            allDay = true
            startDay = startText
            endDay = endText
            start = first
            end = last
        } else if let from = EngineDate.parse(startText), let to = EngineDate.parse(endText) {
            allDay = false
            start = from
            end = to
        } else {
            throw DecodingError.dataCorruptedError(forKey: .start, in: row, debugDescription: "not a time")
        }
    }

    /// The longest note kept: the engine's own bound on a note (`model.MaxComment`).
    static let maxNote = 2_000

    /// The times as `calendar.propose` takes them: RFC 3339 in UTC, or for days the first and the
    /// last (each day's start in UTC, as an event's).
    public static func wire(_ date: Date, allDay: Bool) -> String {
        guard allDay else { return date.formatted(.iso8601) }
        return date.formatted(Date.ISO8601FormatStyle().year().month().day())
    }
}

/// One proposal of a list, nil for one that can't be read: the others still show.
private struct Lossy: Decodable {
    let proposal: EventProposal?

    init(from decoder: any Decoder) throws {
        proposal = try? EventProposal(from: decoder)
    }
}

private struct OneEvent: Decodable, Sendable {
    let event: CalendarEventRow
}

private struct Nothing: Decodable, Sendable {}

extension CalendarEventRow {
    mutating func decodeProposals(_ row: KeyedDecodingContainer<CodingKeys>) throws {
        let listed = (try? row.decodeIfPresent([Lossy].self, forKey: .proposals)) ?? nil
        proposals = (listed ?? []).prefix(5_000).compactMap(\.proposal)
        ownProposal = (try? row.decodeIfPresent(EventProposal.self, forKey: .ownProposal)) ?? nil
        canPropose = try row.decodeIfPresent(Bool.self, forKey: .canPropose) ?? false
        canForward = try row.decodeIfPresent(Bool.self, forKey: .canForward) ?? false
        forwardNote = try row.decodeIfPresent(Bool.self, forKey: .forwardNote) ?? false
    }
}

extension MailInvitation {
    static func proposal(_ row: KeyedDecodingContainer<CodingKeys>) -> EventProposal? {
        (try? row.decodeIfPresent(EventProposal.self, forKey: .proposal)) ?? nil
    }
}

extension EngineClient {
    /// Proposes a new time for an invitation, the whole of it or one occurrence, with the answer
    /// that goes with it, Tentative or Decline (`calendar.propose`). For days, `start` and `end` are
    /// the first and last days' starts in UTC, as an event's.
    public func propose(
        _ event: String, occurrence: String? = nil, start: Date, end: Date, allDay: Bool = false,
        answer: InvitationAnswer = .tentative, comment: String? = nil
    ) async throws(ClientError) {
        var params = [
            "id": event, "start": EventProposal.wire(start, allDay: allDay),
            "end": EventProposal.wire(end, allDay: allDay), "answer": answer == .decline ? "decline" : "tentative"
        ]
        if let occurrence { params["occurrence"] = occurrence }
        if let comment, !comment.isEmpty { params["comment"] = comment }
        _ = try await call("calendar.propose", params, as: Nothing.self)
    }

    /// Moves the owner's meeting, or the occurrence, to the time `guest` proposed
    /// (`calendar.accept_proposal`); the meeting as it is now, nil when the answer carries none.
    public func acceptProposal(
        _ event: String, occurrence: String? = nil, guest: String
    ) async throws(ClientError) -> CalendarEventRow? {
        var params = ["id": event, "guest": guest]
        if let occurrence { params["occurrence"] = occurrence }
        return try await call("calendar.accept_proposal", params, as: OneEvent.self).value.event
    }

    /// Turns down the time `guest` proposed (`calendar.decline_proposal`).
    public func declineProposal(_ event: String, occurrence: String? = nil, guest: String) async throws(ClientError) {
        var params = ["id": event, "guest": guest]
        if let occurrence { params["occurrence"] = occurrence }
        _ = try await call("calendar.decline_proposal", params, as: Nothing.self)
    }

    /// Forwards an invitation, or invites people to the owner's own event (`calendar.forward`).
    public func forward(_ event: String, to: [String], comment: String? = nil) async throws(ClientError) {
        var params = ["id": event, "to": to.joined(separator: ", ")]
        if let comment, !comment.isEmpty { params["comment"] = comment }
        _ = try await call("calendar.forward", params, as: Nothing.self)
    }
}
