// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

private struct InvitationPayload: Decodable, Sendable {
    let invitation: MailInvitation
}

private struct Calendars: Decodable, Sendable {
    let calendars: [CalendarRow]
}

private struct OneCalendar: Decodable, Sendable {
    let calendar: CalendarRow
}

private struct Events: Decodable, Sendable {
    let events: [CalendarEventRow]
}

private struct OneEvent: Decodable, Sendable {
    let event: CalendarEventRow
}

private struct Editing: Decodable, Sendable {
    let edit: EventEditing
}

private struct Saved: Decodable, Sendable {
    let id: String
}

private struct Holds: Decodable, Sendable {
    let holds: Bool
}

private struct Count: Decodable, Sendable {
    let count: Int
}

private struct Nothing: Decodable, Sendable {}

extension EngineClient {
    /// The invitation a message carries (`calendar.invitation`); nil for a message read as none.
    public func invitation(_ message: String) async throws(ClientError) -> MailInvitation? {
        do {
            return try await call("calendar.invitation", ["message": message], as: InvitationPayload.self).value
                .invitation
        } catch .engine(code: "not_found", _, _) {
            return nil
        }
    }

    /// Answers an invitation, the whole of it or one occurrence (`calendar.respond`); `send` false
    /// keeps the reply back where it can be.
    public func respond(
        _ event: String, occurrence: String? = nil, answer: InvitationAnswer, comment: String? = nil, send: Bool = true
    ) async throws(ClientError) {
        var params = ["id": event, "answer": answer.rawValue, "send": send ? "yes" : "no"]
        if let occurrence { params["occurrence"] = occurrence }
        if let comment, !comment.isEmpty { params["comment"] = comment }
        _ = try await call("calendar.respond", params, as: Nothing.self)
    }

    /// Declines an invitation, or one occurrence, and takes it out of the calendar
    /// (`calendar.respond` with `remove`).
    public func declineAndRemove(_ event: String, occurrence: String? = nil) async throws(ClientError) {
        var params = ["id": event, "answer": InvitationAnswer.decline.rawValue, "remove": "yes"]
        if let occurrence { params["occurrence"] = occurrence }
        _ = try await call("calendar.respond", params, as: Nothing.self)
    }

    /// The owner's own reminder on an invitation, or one occurrence; nil takes it off
    /// (`calendar.reminder`).
    public func setReminder(_ event: String, occurrence: String? = nil, minutes: Int?) async throws(ClientError) {
        var params = ["id": event]
        if let occurrence { params["occurrence"] = occurrence }
        if let minutes { params["minutes"] = String(minutes) }
        _ = try await call("calendar.reminder", params, as: Nothing.self)
    }

    /// Takes a cancelled meeting out of the calendar (`calendar.remove_cancelled`).
    public func removeCancelled(_ event: String) async throws(ClientError) {
        _ = try await call("calendar.remove_cancelled", ["id": event], as: Nothing.self)
    }

    /// Sends again the reply to an invitation that could not be sent (`calendar.retry_reply`).
    public func retryReply(_ event: String) async throws(ClientError) {
        _ = try await call("calendar.retry_reply", ["id": event], as: Nothing.self)
    }

    /// Every calendar (`calendar.list`).
    public func calendars() async throws(ClientError) -> [CalendarRow] {
        try await call("calendar.list", as: Calendars.self).value.calendars
    }

    /// The occurrences between two times, every page of them, at most `limit` (`calendar.events`);
    /// `calendars` keeps only those calendars' (nil: every calendar's), `people` only the events
    /// one of those addresses organises or attends (nil: everyone's).
    public func events(
        from: Date, to: Date, calendars: [String]? = nil, people: [String]? = nil, limit: Int = 5_000
    ) async throws(ClientError) -> [CalendarEventRow] {
        var params = ["from": from.formatted(.iso8601), "to": to.formatted(.iso8601), "limit": String(min(limit, 200))]
        if let calendars {
            // Not one calendar chosen shows none.
            guard !calendars.isEmpty else { return [] }
            params["calendars"] = calendars.joined(separator: ",")
        }
        if let people {
            guard !people.isEmpty else { return [] }
            params["people"] = people.joined(separator: ",")
        }
        var found: [CalendarEventRow] = []
        var page = try await call("calendar.events", params, as: Events.self)
        found += page.value.events
        while let next = page.next, found.count < limit {
            page = try await call("calendar.events", cursor: next, as: Events.self)
            found += page.value.events
        }
        return Array(found.prefix(limit))
    }

    /// One occurrence of an event with its notes and people (`calendar.event`); nil when the
    /// calendar no longer holds it. Its first 50 guests, the rest counted, or with `allAttendees`
    /// every one.
    public func event(
        _ id: String, occurrence: String? = nil, allAttendees: Bool = false
    ) async throws(ClientError) -> CalendarEventRow? {
        var params = ["id": id]
        if let occurrence { params["occurrence"] = occurrence }
        if allAttendees { params["attendees"] = "all" }
        do {
            return try await call("calendar.event", params, as: OneEvent.self).value.event
        } catch .engine(code: "not_found", _, _) {
            return nil
        }
    }

    /// The events whose text holds the words, one occurrence of each (`calendar.search`).
    public func searchEvents(_ query: String, limit: Int = 20) async throws(ClientError) -> [CalendarEventRow] {
        try await call("calendar.search", ["query": query, "limit": String(min(max(limit, 1), 100))], as: Events.self)
            .value.events
    }

    /// What the editor opens with: the occurrence alone, or the whole series with the occurrence's
    /// times (`calendar.edit`).
    public func editing(
        _ id: String, occurrence: String? = nil, wholeSeries: Bool
    ) async throws(ClientError) -> EventEditing {
        var params = ["id": id, "scope": wholeSeries ? "event" : "occurrence"]
        if let occurrence { params["occurrence"] = occurrence }
        return try await call("calendar.edit", params, as: Editing.self).value.edit
    }

    /// Stores what the editor saves (`calendar.save`); the event's id. A daemon from before
    /// `rule_parts` can't be given a rule the owner chose (it takes only an RRULE's text, which the
    /// engine alone writes): such a save is refused before anything is asked, so the event is never
    /// saved without its repeat. A rule kept as it came goes as its text, which every daemon takes.
    public func save(_ event: EventSave) async throws(ClientError) -> String {
        if event.ruleParts != nil, !(try await takes("rule_parts", in: "calendar.save")) {
            throw .engine(code: "resolve_failed", message: "calendar.save takes no rule_parts here", payload: nil)
        }
        return try await call("calendar.save", event.params, as: Saved.self).value.id
    }

    /// Whether the calendar can hold the rule from the start (`calendar.rule_check`). A daemon from
    /// before `rule_parts` is not asked: its save refuses the rule anyway (`save`).
    public func ruleHolds(
        calendar: String, rule: RecurrenceRule, start: EditTime
    ) async throws(ClientError) -> Bool {
        guard try await takes("rule_parts", in: "calendar.rule_check") else { return true }
        return try await call(
            "calendar.rule_check", ["calendar": calendar, "rule_parts": rule.json ?? "", "start": start.text],
            as: Holds.self
        ).value.holds
    }

    /// Deletes the event or one occurrence (`calendar.delete`); a meeting with guests is
    /// `has_guests`, cancelled with `cancelMeeting`.
    public func deleteEvent(_ id: String, occurrence: String? = nil) async throws(ClientError) {
        _ = try await call("calendar.delete", Self.idParams(id, occurrence), as: Nothing.self)
    }

    /// Tells the guests the meeting, or one occurrence, is cancelled, then deletes it
    /// (`calendar.cancel_meeting`).
    public func cancelMeeting(_ id: String, occurrence: String? = nil) async throws(ClientError) {
        _ = try await call("calendar.cancel_meeting", Self.idParams(id, occurrence), as: Nothing.self)
    }

    /// Keeps the owner's changes over the server's version, or the server's (`calendar.resolve`);
    /// keeping the owner's where it tells people is `has_guests`, done with `resolveMeeting`.
    public func resolve(_ id: String, keepMine: Bool) async throws(ClientError) {
        _ = try await call("calendar.resolve", ["id": id, "keep": keepMine ? "mine" : "theirs"], as: Nothing.self)
    }

    /// Sends the owner's changes again over the server's version, telling who they tell
    /// (`calendar.resolve_meeting`).
    public func resolveMeeting(_ id: String) async throws(ClientError) {
        _ = try await call("calendar.resolve_meeting", ["id": id], as: Nothing.self)
    }

    /// Gives up the owner's change the server refused (`calendar.discard_failed`).
    public func discardFailedChange(_ id: String) async throws(ClientError) {
        _ = try await call("calendar.discard_failed", ["id": id], as: Nothing.self)
    }

    /// Makes the calendar the one new events go in (`calendar.default`).
    public func setDefaultCalendar(_ id: String) async throws(ClientError) {
        _ = try await call("calendar.default", ["calendar": id], as: Nothing.self)
    }

    /// How many of the account's calendar changes are not on the server yet (`calendar.pending`).
    public func pendingEventChanges(account: String) async throws(ClientError) -> Int {
        try await call("calendar.pending", ["account": account], as: Count.self).value.count
    }

    /// Fetches and reads a published calendar once, keeping nothing (`subscriptions.preview`).
    public func previewSubscription(_ address: String) async throws(ClientError) -> SubscriptionPreview {
        try await call("subscriptions.preview", ["address": address], as: SubscriptionPreview.self).value
    }

    /// Subscribes to a published calendar (`subscriptions.add`); `color` `#RRGGBB`.
    public func subscribe(_ address: String, name: String, color: String? = nil) async throws(ClientError)
        -> CalendarRow {
        var params = ["address": address]
        if !name.isEmpty { params["name"] = name }
        if let color { params["color"] = color }
        return try await call("subscriptions.add", params, as: OneCalendar.self).value.calendar
    }

    /// Renames and recolours a subscribed calendar (`subscriptions.update`).
    public func updateSubscription(_ id: String, name: String, color: String) async throws(ClientError)
        -> CalendarRow {
        try await call("subscriptions.update", ["calendar": id, "name": name, "color": color], as: OneCalendar.self)
            .value.calendar
    }

    /// Forgets a subscribed calendar with its events (`subscriptions.remove`).
    public func unsubscribe(_ id: String) async throws(ClientError) {
        _ = try await call("subscriptions.remove", ["calendar": id], as: Nothing.self)
    }

    /// A list of guests as the calendar commands read it: each address, a named one as
    /// `Name <email>`, the name without what would split or bracket it.
    static func guestList(_ list: [MailAddress]) -> String {
        list.map { address in
            let name = (address.name ?? "").filter { !",;<>\"\\".contains($0) && !$0.isNewline }
                .trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? address.email : "\(name) <\(address.email)>"
        }.joined(separator: ", ")
    }

    private static func idParams(_ id: String, _ occurrence: String?) -> [String: String] {
        var params = ["id": id]
        if let occurrence { params["occurrence"] = occurrence }
        return params
    }
}

private struct FoundCalendar: Decodable, Sendable {
    var calendar: String
}

extension EngineClient {
    /// The phone's handover finds a calendar the Swift engine knew by where it is
    /// (`calendar.find`): an account's (by its id) at the address its server gave it, or a
    /// subscribed one (`subscription:<key>`, no account). Its id; nil when the engine has none there.
    public func findCalendar(account: String?, href: String) async throws(ClientError) -> String? {
        var params = ["href": href]
        if let account { params["account"] = account }
        do {
            return try await call("calendar.find", params, as: FoundCalendar.self).value.calendar
        } catch .engine(code: "not_found", _, _) {
            return nil
        }
    }
}
