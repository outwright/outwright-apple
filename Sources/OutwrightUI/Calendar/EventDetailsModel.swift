// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import Observation
import OutwrightClient

/// A request to show an event's details: one occurrence of it (by the token a list gave), or the
/// event when it does not recur.
public struct EventRequest: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let event: String
    public let occurrence: String?

    public init(id: UUID = UUID(), event: String, occurrence: String?) {
        self.id = id
        self.event = event
        self.occurrence = occurrence
    }

    /// The beginning of every reminder's identifier, as the engine hands reminders to the phone.
    public static let reminderPrefix = "outwright.event."

    /// From a tapped reminder's `userInfo`, as the engine's reminders carry it (`sync.reminders_again`):
    /// the event's id, and for an occurrence of a series its token; nil when it names no event.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let event = userInfo["event"] as? String, Self.isWord(event) else { return nil }
        let occurrence = (userInfo["occurrence"] as? String).flatMap { Self.isWord($0) ? $0 : nil }
        self.init(event: event, occurrence: occurrence)
    }

    /// A short id or token: not empty, no space, nothing a sentence needs.
    private static func isWord(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 256 && !text.contains(where: { $0.isWhitespace || $0.isNewline })
    }
}

/// One event's details as the details sheet shows them, from the engine; everything in it is the
/// sender's text, data only. What the owner can do (answer, keep the reply back, remove) is the
/// engine's.
@Observable @MainActor
final class EventDetailsModel {
    private(set) var event: CalendarEventRow?
    private(set) var calendar: CalendarRow?
    private(set) var account: EngineAccount?
    /// The web links in the place and the notes, found once per load.
    private(set) var links: [URL] = []
    /// The link that joins the meeting (`EventLinks.meeting`), one of `links`.
    var meeting: URL? { EventLinks.meeting(join: event?.join, in: links) }
    /// The links but the meeting's, behind More links.
    var otherLinks: [URL] { links.filter { $0 != meeting } }
    /// The engine could not be read: the sheet may be out of date, and says so.
    private(set) var failed = false
    /// The first read has ended.
    private(set) var loaded = false

    @ObservationIgnored let app: AppModel
    @ObservationIgnored let request: EventRequest
    @ObservationIgnored let phone: Calendar
    /// Where the owner's calendar colours are kept (`CalendarColors`).
    @ObservationIgnored private let defaults: UserDefaults

    init(
        app: AppModel, request: EventRequest, calendar: Calendar = .autoupdatingCurrent,
        defaults: UserDefaults = .standard
    ) {
        self.app = app
        self.request = request
        phone = calendar
        self.defaults = defaults
    }

    /// Reads the event again; an event the calendar no longer has goes (the sheet then says so).
    /// Not read is not gone: what was shown stays, under the banner.
    func reload() async {
        // Before the engine answers (a reminder's tap at a cold launch) nothing is read: the view
        // reads again once it does (`calendarReads`).
        guard app.calendarReads.ready else { return }
        let request = request
        let read = await app.onEngineResult { client throws(ClientError) in
            try await client.event(request.event, occurrence: request.occurrence)
        }
        loaded = true
        guard case .success(let found) = read else {
            failed = true
            return
        }
        failed = false
        guard let found else {
            event = nil
            calendar = nil
            account = nil
            links = []
            return
        }
        // Everything the event itself carries is shown at once, with its title (Join among it);
        // only the calendar's colour waits for the calendars' read.
        let foundLinks = EventLinks.find(in: found.place + "\n" + found.notes)
        if foundLinks != links { links = foundLinks }
        account = app.engineAccounts.first { $0.id == found.account }
        if found != event { event = found }
        let calendars = await app.onEngine { client throws(ClientError) in try await client.calendars() } ?? []
        calendar = calendars.first { $0.id == found.calendar }
            .map { CalendarColors.applied($0, CalendarColors.chosen(defaults)) }
    }

    /// The owner may change or delete it: an own event in a writable calendar.
    var canEdit: Bool { event?.editable ?? false }

    /// The event repeats: an edit or a delete asks whether it is for this occurrence or the series.
    var isSeries: Bool { event?.series ?? false }

    /// This occurrence alone; nil for an event that does not repeat.
    var occurrenceScope: EventScope? {
        guard isSeries, let token = event?.occurrence else { return nil }
        return .occurrence(token)
    }

    /// How many of the owner's changes a conflict with the server's newer version holds, all of which
    /// Apply again sends; 0 without a conflict.
    var conflictChanges: Int { event?.conflict ?? 0 }

    /// The server refused the owner's last change.
    var changeFailed: Bool { event?.changeFailed ?? false }

    // MARK: An invitation

    /// Someone else's meeting the owner is invited to: answered, not changed.
    var isInvitation: Bool { event?.invitation ?? false }

    /// The owner's own answer, when the owner is an attendee.
    var response: Attendee.Response? { InvitationCardModel.response(event?.response) }

    /// Accept, Tentative and Decline: an invitation the organiser has not called off, in a writable calendar.
    var canAnswer: Bool { event?.canAnswer ?? false }

    /// The owner's own reminder on an invitation can be changed (RFC 6638 lets an attendee).
    var canEditReminder: Bool { isInvitation && calendar.map { !$0.readOnly } == true }

    /// Delete on an invitation declines it.
    var canDecline: Bool { canAnswer }

    /// "Don't send a response" is offered where the reply can be kept back (the engine's).
    var canWithholdReply: Bool { event?.canWithholdReply ?? false }

    /// A comment can go with the answer wherever the reply can be kept back.
    var canComment: Bool { canWithholdReply }

    /// The organiser called it off and the owner did not organise it: it can go from the calendar.
    var canRemoveCancelled: Bool { event?.canRemove ?? false }

    /// The server took the owner's answer, but its reply mail could not be sent: Retry sends it.
    var replyFailed: Bool { event?.replyFailed ?? false }

    /// Answers the invitation, for this occurrence or the whole event. A reply always goes where the
    /// owner cannot keep it back (the server sends it). The owner's `comment` goes with the reply.
    func answer(
        _ response: Attendee.Response, sendReply: Bool, scope: EventScope, comment: String? = nil
    ) async throws(InvitationError) {
        guard let id = event?.id, let answer = InvitationCard.answer(response) else { return }
        let sends = sendReply || !canWithholdReply
        try await invitationChange { client throws(ClientError) in
            try await client.respond(
                id, occurrence: scope.occurrence, answer: answer, comment: sends ? comment : nil, send: sends)
        }
    }

    /// The owner's own reminder, in minutes before the start; nil for none.
    func setReminder(_ minutes: Int?, scope: EventScope) async throws(InvitationError) {
        guard let id = event?.id else { return }
        try await invitationChange { client throws(ClientError) in
            try await client.setReminder(id, occurrence: scope.occurrence, minutes: minutes)
        }
    }

    /// Delete on an invitation: a decline, sent to the organiser.
    func declineByDeleting(scope: EventScope) async throws(InvitationError) {
        guard let id = event?.id else { return }
        try await invitationChange { client throws(ClientError) in
            try await client.declineAndRemove(id, occurrence: scope.occurrence)
        }
    }

    /// Takes a cancelled meeting out of the calendar.
    func removeFromCalendar() async throws(InvitationError) {
        guard let id = event?.id else { return }
        try await invitationChange { client throws(ClientError) in try await client.removeCancelled(id) }
    }

    /// Queues the owner's current answer again, for the reply that could not be sent.
    func retryReply() async throws(InvitationError) {
        guard let id = event?.id else { return }
        try await invitationChange { client throws(ClientError) in try await client.retryReply(id) }
    }

    func invitationChange(
        _ change: @Sendable (EngineClient) async throws(ClientError) -> Void
    ) async throws(InvitationError) {
        if case .failure(let error) = await app.onEngineResult(change) { throw InvitationError(error) }
        await reload()
    }

    /// Deletes the whole event or this occurrence; it is gone from the views at once. A meeting with
    /// guests is cancelled: they are told.
    func delete(scope: EventScope) async throws(ClientError) {
        guard let id = event?.id else { return }
        try await mutate { client throws(ClientError) in
            do throws(ClientError) {
                try await client.deleteEvent(id, occurrence: scope.occurrence)
            } catch .engine(code: "has_guests", _, _) {
                try await client.cancelMeeting(id, occurrence: scope.occurrence)
            }
        }
    }

    /// Sends the owner's changes again, over the server's newer version; who they tell is told.
    func applyAgain() async throws(ClientError) {
        guard let id = event?.id else { return }
        try await mutate { client throws(ClientError) in
            do throws(ClientError) {
                try await client.resolve(id, keepMine: true)
            } catch .engine(code: "has_guests", _, _) {
                try await client.resolveMeeting(id)
            }
        }
    }

    /// Keeps the server's version and drops the owner's change.
    func discard() async throws(ClientError) {
        guard let id = event?.id else { return }
        try await mutate { client throws(ClientError) in try await client.resolve(id, keepMine: false) }
    }

    /// Gives up the change the server did not take: the server's version comes back (an event it
    /// never had goes).
    func discardFailedChange() async throws(ClientError) {
        guard let id = event?.id else { return }
        try await mutate { client throws(ClientError) in try await client.discardFailedChange(id) }
    }

    private func mutate(
        _ change: @Sendable (EngineClient) async throws(ClientError) -> Void
    ) async throws(ClientError) {
        if case .failure(let error) = await app.onEngineResult(change) { throw error }
        await reload()
    }

    var timeText: String {
        guard let event else { return "" }
        return EventText.time(event, in: phone)
    }

    /// The time in the event's own zone, when that zone's clock differs from the phone's at the time.
    var zoneNote: String? {
        guard let event, let zone = event.zone, let offset = event.zoneOffset else { return nil }
        return EventText.zoneNote(start: event.start, end: event.end, zone: zone, offset: offset, phone: phone)
    }

    /// The organiser's name, else their address; nil when there is none.
    var organizer: String? {
        guard let address = organizerAddress else { return nil }
        return address.name ?? address.email
    }

    /// The organiser's address, named from their attendee line when the organiser line has none.
    var organizerAddress: MailAddress? {
        guard let event, let organizer = event.organizer, !organizer.email.isEmpty else { return nil }
        let line = event.attendees.first { $0.email.lowercased() == organizer.email.lowercased() }
        return Self.address(organizer.email, name: organizer.name ?? line?.name)
    }

    /// Who Email attendees writes to: the organiser and everyone invited, each once, but the account's
    /// own and extra addresses.
    var emailPeople: [MailAddress] {
        guard let event else { return [] }
        var seen: Set<String> = account?.ownAddresses ?? []
        var result: [MailAddress] = []
        if let organizer = organizerAddress, seen.insert(organizer.email.lowercased()).inserted {
            result.append(organizer)
        }
        for attendee in event.attendees where seen.insert(attendee.email.lowercased()).inserted {
            result.append(Self.address(attendee.email, name: attendee.name))
        }
        return result
    }

    /// A person's card, opened over the account the event is in.
    func person(_ address: MailAddress) -> PersonRequest {
        PersonRequest(address: address, account: event?.account)
    }

    static func address(_ email: String, name: String?) -> MailAddress {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return MailAddress(name: name.isEmpty ? nil : name, email: email)
    }

    /// Email attendees: the organiser and everyone invited, those beyond what the details carry
    /// too (read again with every guest), each once, but the account.
    func everyoneToEmail() async -> [MailAddress] {
        guard let event, event.attendeesMore > 0 else { return emailPeople }
        let request = request
        guard let whole = await app.onEngine({ client throws(ClientError) in
            try await client.event(request.event, occurrence: request.occurrence, allAttendees: true)
        }), let all = whole else { return emailPeople }
        var seen: Set<String> = account?.ownAddresses ?? []
        var result: [MailAddress] = []
        if let organizer = organizerAddress, seen.insert(organizer.email.lowercased()).inserted {
            result.append(organizer)
        }
        for attendee in all.attendees where seen.insert(attendee.email.lowercased()).inserted {
            result.append(Self.address(attendee.email, name: attendee.name))
        }
        return result
    }

    /// How many guests there are beyond those listed.
    var moreAttendees: Int { event?.attendeesMore ?? 0 }

    /// Everyone invited but the organiser, with their answers.
    var attendees: [EventAttendee] {
        guard let event else { return [] }
        let organizer = event.organizer?.email.lowercased()
        return event.attendees.filter { $0.email.lowercased() != organizer }
    }

    var reminderText: String {
        guard let minutes = event?.reminder else { return L10n.string("None", locale: phone.locale ?? .current) }
        return EventText.reminder(minutes, locale: phone.locale ?? .current)
    }

    /// How the series repeats; nil for an event that does not.
    var repeatText: String? {
        guard let event, event.series else { return nil }
        return EventText.repeats(event.ruleParts, calendar: phone)
    }
}
