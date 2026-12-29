// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient

/// Why an answer, a removal or a retry did not go through.
enum InvitationError: Error, Equatable {
    case store
    /// The event cannot be answered or removed (not an invitation, a read-only calendar).
    case readOnly
    /// The account has no Drafts folder yet, where the reply mail is kept until it is sent.
    case noDraftsFolder

    init(_ error: ClientError) {
        switch error {
        case .engine(code: "not_editable", _, _): self = .readOnly
        case .engine(code: "no_folder", _, _): self = .noDraftsFolder
        default: self = .store
        }
    }
}

/// What the meeting card above an invitation message says.
enum Headline: Equatable {
    /// "Maja Ek invited you".
    case invited
    /// The organiser changed the meeting; when its time moved, the owner is asked again.
    case updated(timeMoved: Bool)
    case cancelled
    /// Someone answered the owner's own meeting.
    case replied(name: String, response: Attendee.Response)
    /// A newer version of the meeting came since this message.
    case outdated
    /// A guest proposed a new time for the owner's meeting.
    case proposed(name: String)
    /// The organiser declined the time the owner proposed.
    case proposalDeclined(name: String)
}

/// The meeting card of a message read as an invitation (REQUEST, ADD, CANCEL or REPLY), from the
/// engine (`calendar.invitation`): the meeting as the calendar holds it, the owner's calendar around
/// its time, and the answers. Whether it is shown and what the owner can do are the engine's; a
/// message it shows no card for is an ordinary message. Everything shown is the sender's text,
/// data only.
@Observable @MainActor
final class InvitationCardModel {
    private(set) var invitation: MailInvitation?
    /// The occurrence the message is about, as the calendar holds it now.
    private(set) var event: CalendarEventRow?
    /// The owner's timed events overlapping the hour before the meeting to the hour after it.
    private(set) var around: [CalendarEventRow] = []
    /// What was last shown: a cancelled meeting removed from the calendar is still named on the card.
    private var shownRow: CalendarEventRow?
    private var colors: [String: Int] = [:]
    /// The message: its sender (for a REPLY, the attendee who answered) and subject.
    private var row: MailRow?

    @ObservationIgnored let app: AppModel
    @ObservationIgnored let message: String
    @ObservationIgnored let phone: Calendar

    init(app: AppModel, message: String, calendar: Calendar = .autoupdatingCurrent) {
        self.app = app
        self.message = message
        phone = calendar
    }

    /// Reads the invitation, the message and the calendar around it from the engine again.
    func reload() async {
        let message = message
        guard let found = await app.onEngine({ client throws(ClientError) in try await client.invitation(message) })
        else { return }
        invitation = found
        if row == nil {
            row = await app.onEngine { client throws(ClientError) in try await client.rows([message]) }?.first
        }
        let current = found?.event
        event = current
        if let current { shownRow = current }
        let shown = current ?? shownRow
        joinLink = shown.flatMap { held in
            EventLinks.meeting(join: held.join, in: EventLinks.find(in: held.place + "\n" + held.notes))
        }
        guard let event, let range = stripRange(of: event) else {
            around = []
            return
        }
        let calendars = await app.onEngine { client throws(ClientError) in try await client.calendars() } ?? []
        colors = Dictionary(calendars.map { ($0.id, $0.colorValue) }, uniquingKeysWith: { first, _ in first })
        let (from, to) = (range.lowerBound, range.upperBound)
        let events = await app.onEngine { client throws(ClientError) in
            try await client.events(from: from, to: to)
        } ?? []
        around = events.filter { $0.id != current?.id && !$0.allDay }
    }

    /// A calendar's colour (0xRRGGBB).
    func color(of id: String) -> Int { colors[id] ?? 0x8A8F98 }

    /// The hours the strip shows: the meeting's, an hour either side; nil for an all-day meeting.
    func stripRange(of meeting: CalendarEventRow? = nil) -> ClosedRange<Date>? {
        guard let occurrence = meeting ?? shownRow, !occurrence.allDay else { return nil }
        let start = occurrence.start.addingTimeInterval(-3_600)
        return start...max(occurrence.end, occurrence.start).addingTimeInterval(3_600)
    }

    // MARK: What the card shows

    /// The engine shows the card for a message that changed the calendar, or a REPLY from a guest of
    /// the account's own meeting.
    var isShown: Bool { invitation?.shown ?? false }

    var headline: Headline {
        guard let invitation else { return .invited }
        if invitation.method == .reply, let email = invitation.replyEmail {
            return .replied(name: name(of: email), response: Self.response(invitation.replyResponse) ?? .needsAction)
        }
        if let proposalHeadline { return proposalHeadline }
        if invitation.outdated { return .outdated }
        if invitation.method == .cancel { return .cancelled }
        if invitation.update { return .updated(timeMoved: invitation.timeMoved ?? false) }
        return .invited
    }

    /// The meeting shown: the occurrence the message is about, or the one last held.
    var meeting: CalendarEventRow? { event ?? shownRow }

    /// The meeting's title as the calendar holds it, else as the message's iCalendar gave it, else the
    /// message's subject.
    var title: String {
        if let held = (invitation?.event ?? shownRow)?.title { return held }
        if let given = invitation?.title, !given.isEmpty { return given }
        return row?.subject ?? ""
    }

    var place: String { (invitation?.event ?? shownRow)?.place ?? "" }

    /// The link that joins the meeting: the event's own, else a meeting service's link in its place
    /// or notes (`EventLinks.meeting`), found once per read; nil for none.
    private(set) var joinLink: URL?

    var timeText: String {
        guard let occurrence = meeting else { return "" }
        return EventText.time(occurrence, in: phone)
    }

    /// The time in the meeting's own zone, when that zone's clock differs from the phone's.
    var zoneNote: String? {
        guard let occurrence = meeting, let zone = invitation?.zone, let offset = invitation?.zoneOffset
        else { return nil }
        return EventText.zoneNote(
            start: occurrence.start, end: occurrence.end, zone: zone, offset: offset, phone: phone)
    }

    /// The organiser's name (from the meeting), else their address; empty when there is none.
    var organizer: String {
        guard let organizer = (invitation?.event ?? shownRow)?.organizer else { return "" }
        if let name = organizer.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        return name(of: organizer.email)
    }

    /// Who forwarded the invitation (one of its guests), by name as `name(of:)` gives it; empty when
    /// it came from its organiser.
    var forwardedBy: String {
        guard let email = invitation?.forwardedBy, !email.isEmpty else { return "" }
        return name(of: email)
    }

    /// An attendee's name as the meeting holds it, else as the message's sender gave it, else the address.
    func name(of email: String) -> String {
        let line = (invitation?.event ?? shownRow)?.attendees.first { $0.email.lowercased() == email.lowercased() }
        var name = line?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty, let sender = row?.from, sender.email.lowercased() == email.lowercased() {
            name = sender.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        return name.isEmpty ? email : name
    }

    /// The owner's own answer (`accepted`, …), when the owner is an attendee.
    var response: String? { invitation?.event?.response }

    var canAnswer: Bool { invitation?.canAnswer ?? false }
    var canRemove: Bool { invitation?.canRemove ?? false }
    var canWithholdReply: Bool { invitation?.canWithholdReply ?? false }
    /// A comment can go with the answer wherever the reply can be kept back.
    var canComment: Bool { canWithholdReply }
    /// The message is about one occurrence of a series: the answer asks for it or the whole series.
    var forOccurrence: Bool { invitation?.forOccurrence ?? false }
    var replyFailed: Bool { invitation?.replyFailed ?? false }
    var replySentByServer: Bool { invitation?.replySentByServer ?? false }

    /// A response word of the engine's as the calendar's controls take it.
    nonisolated static func response(_ word: String?) -> Attendee.Response? {
        switch word {
        case "needsAction": .needsAction
        case "accepted": .accepted
        case "tentative": .tentative
        case "declined": .declined
        case "delegated": .delegated
        default: nil
        }
    }

    // MARK: Actions

    /// Answers the meeting, for the occurrence or the whole event. A reply always goes where the owner
    /// cannot keep it back; the owner's `comment` goes with the reply.
    func answer(
        _ answer: InvitationAnswer, sendReply: Bool, forOccurrence: Bool, comment: String? = nil
    ) async throws(InvitationError) {
        guard let event = invitation?.event else { return }
        let sends = sendReply || !canWithholdReply
        let occurrence = forOccurrence ? event.occurrence : nil
        try await change { client throws(ClientError) in
            try await client.respond(
                event.id, occurrence: occurrence, answer: answer, comment: sends ? comment : nil, send: sends)
        }
    }

    /// Takes the cancelled meeting out of the calendar.
    func removeFromCalendar() async throws(InvitationError) {
        guard let id = invitation?.event?.id else { return }
        try await change { client throws(ClientError) in try await client.removeCancelled(id) }
    }

    /// Queues the owner's current answer again, for the reply that could not be sent.
    func retryReply() async throws(InvitationError) {
        guard let id = invitation?.event?.id else { return }
        try await change { client throws(ClientError) in try await client.retryReply(id) }
    }

    func change(
        _ body: @Sendable (EngineClient) async throws(ClientError) -> Void
    ) async throws(InvitationError) {
        if case .failure(let error) = await app.onEngineResult(body) { throw InvitationError(error) }
        await reload()
    }
}
