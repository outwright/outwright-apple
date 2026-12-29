// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes

/// The engine's calendar for the screens' tests, held in memory and answered as
/// `protocol.md` has the calendar and subscription commands: just enough of each for the
/// screens to be driven, and nothing the engine decides beyond what a test sets.
struct FakeCalendar: Sendable {
    /// The calendars `calendar.list` gives, as its rows.
    var calendars: [[String: JSONValue]] = []
    /// The events, one occurrence each, as the lists give them (`calendar.event` gives the same).
    var events: [[String: JSONValue]] = []
    /// What `calendar.edit` opens with, by event id; one not set is made from the event's row.
    var edits: [String: [String: JSONValue]] = [:]
    /// The people `mail.people` gives.
    var people: [MailAddress] = []
    /// The published calendars on the web, by address: their name and events.
    var feeds: [String: SubscriptionPreview] = [:]
    /// Rules a calendar can't hold, by calendar id (a Microsoft 365 calendar's).
    var unholdable: [String: [RecurrenceRule]] = [:]
    /// Changes not yet on the server, by account.
    var pending: [String: Int] = [:]
    /// Commands that fail with this code, by name.
    var failing: [String: String] = [:]
    /// Every `calendar.save` taken, its params.
    private(set) var saves: [[String: String]] = []
    private var numbers = 100

    // MARK: - Making the calendar

    @discardableResult
    mutating func addCalendar(
        _ name: String, account: String?, color: String = "#2F6FDB", readOnly: Bool = false, isDefault: Bool = false,
        refused: Int = 0, failure: String? = nil
    ) -> String {
        numbers += 1
        let id = "k\(numbers)"
        var row: [String: JSONValue] = [
            "id": .string(id), "name": .string(name), "color": .string(color),
            "read_only": .bool(readOnly || account == nil), "default": .bool(isDefault), "subscribed": .bool(account == nil)
        ]
        if let account { row["account"] = .string(account) }
        if refused > 0 { row["refused"] = .number(Double(refused)) }
        if let failure { row["failure"] = .string(failure) }
        if account == nil { row["host"] = .string("example.org") }
        calendars.append(row)
        return id
    }

    /// A timed event; `extra` adds or replaces fields (`series`, `occurrence`, `invitation`, …).
    @discardableResult
    mutating func addEvent(
        _ title: String, calendar: String, start: Date, minutes: Int = 60, extra: [String: JSONValue] = [:]
    ) -> String {
        numbers += 1
        let id = "e\(numbers)"
        var row: [String: JSONValue] = [
            "id": .string(id), "calendar": .string(calendar), "title": .string(title),
            "start": .string(start.formatted(.iso8601)),
            "end": .string(start.addingTimeInterval(Double(minutes) * 60).formatted(.iso8601)),
            "status": .string("confirmed"), "show_as": .string("busy"), "editable": .bool(true)
        ]
        if let account = calendars.first(where: { $0["id"]?.string == calendar })?["account"] { row["account"] = account }
        for (key, value) in extra { row[key] = value }
        events.append(row)
        return id
    }

    /// An all-day event from the first day to the last (`2026-11-10`).
    @discardableResult
    mutating func addAllDay(_ title: String, calendar: String, first: String, last: String) -> String {
        let id = addEvent(title, calendar: calendar, start: .distantPast)
        change(id, ["start": .string(first), "end": .string(last), "all_day": .bool(true)])
        return id
    }

    func event(_ id: String) -> [String: JSONValue]? {
        events.first { $0["id"]?.string == id }
    }

    mutating func change(_ id: String, _ fields: [String: JSONValue]) {
        guard let index = events.firstIndex(where: { $0["id"]?.string == id }) else { return }
        for (key, value) in fields { events[index][key] = value }
    }

    // MARK: - Answering

    /// The answer to a calendar command; nil for a command that is none of these.
    mutating func answer(_ request: CommandRequest, chosen: Bool) -> [JSONValue]? {
        let params = request.params
        if let code = failing[request.command] { return [ScriptedEngine.error(code)] }
        switch request.command {
        case "calendar.list": return result(["calendars": .array(calendars.map(JSONValue.object))])
        case "calendar.events": return result(["events": .array(listed(params).map(JSONValue.object))])
        case "calendar.event":
            guard var row = event(params["id"] ?? "") else { return [ScriptedEngine.error("not_found")] }
            // The first 50 guests, the rest counted, unless all are asked for (as the engine).
            if params["attendees"] != "all", case .array(let people)? = row["attendees"], people.count > 50 {
                row["attendees"] = .array(Array(people.prefix(50)))
                row["attendees_more"] = .number(Double(people.count - 50))
            }
            return result(["event": .object(row)])
        case "calendar.search":
            let words = (params["query"] ?? "").lowercased()
            let found = events.filter { ($0["title"]?.string ?? "").lowercased().contains(words) }
            return result(["events": .array(found.map(JSONValue.object))])
        case "calendar.edit": return edit(params)
        case "calendar.save": return save(params)
        case "calendar.rule_check":
            let rule = Self.rule(params["rule_parts"])
            let holds = !(unholdable[params["calendar"] ?? ""]?.contains { $0 == rule } ?? false)
            return result(["holds": .bool(holds)])
        case "calendar.delete":
            guard let row = event(params["id"] ?? "") else { return [ScriptedEngine.error("not_found")] }
            if case .array(let guests)? = row["attendees"], !guests.isEmpty { return [ScriptedEngine.error("has_guests")] }
            events.removeAll { $0["id"]?.string == params["id"] }
            return result(["id": .string(params["id"] ?? "")])
        case "calendar.cancel_meeting", "calendar.remove_cancelled":
            events.removeAll { $0["id"]?.string == params["id"] }
            return result(["id": .string(params["id"] ?? "")])
        case "calendar.respond":
            let answered = ["accept": "accepted", "tentative": "tentative", "decline": "declined"][params["answer"] ?? ""]
            if params["remove"] == "yes" {
                events.removeAll { $0["id"]?.string == params["id"] }
            } else {
                change(params["id"] ?? "", ["response": .string(answered ?? "")])
            }
            return result(["id": .string(params["id"] ?? ""), "response": .string(answered ?? ""), "sent": .bool(true)])
        case "calendar.propose", "calendar.accept_proposal", "calendar.decline_proposal", "calendar.forward":
            return proposal(request.command, params)
        case "calendar.reminder":
            let minutes = params["minutes"].flatMap(Double.init).map(JSONValue.number) ?? .null
            change(params["id"] ?? "", ["reminder": minutes])
            return result(["id": .string(params["id"] ?? "")])
        case "calendar.resolve":
            guard let row = event(params["id"] ?? "") else { return [ScriptedEngine.error("not_found")] }
            if params["keep"] == "mine", case .number(let tells)? = row["tells"], tells > 0 {
                return [ScriptedEngine.error("has_guests")]
            }
            change(params["id"] ?? "", ["conflict": .number(0)])
            return result(["event": .object(event(params["id"] ?? "") ?? [:])])
        case "calendar.resolve_meeting":
            change(params["id"] ?? "", ["conflict": .number(0), "tells": .number(0)])
            return result(["event": .object(event(params["id"] ?? "") ?? [:])])
        case "calendar.discard_failed", "calendar.retry_reply":
            change(params["id"] ?? "", ["change_failed": .bool(false), "reply_failed": .bool(false)])
            return result(["id": .string(params["id"] ?? "")])
        case "calendar.default":
            for index in calendars.indices {
                calendars[index]["default"] = .bool(calendars[index]["id"]?.string == params["calendar"])
            }
            return result(["calendar": .string(params["calendar"] ?? "")])
        case "calendar.pending": return result(["count": .number(Double(pending[params["account"] ?? ""] ?? 0))])
        case "mail.people":
            return result(["people": .array(people.map { person in
                .object(["name": .string(person.name ?? ""), "email": .string(person.email)])
            })])
        case "subscriptions.preview", "subscriptions.add": return subscription(request.command, params)
        case "subscriptions.update":
            guard let index = calendars.firstIndex(where: { $0["id"]?.string == params["calendar"] }) else {
                return [ScriptedEngine.error("not_found")]
            }
            calendars[index]["name"] = .string(params["name"] ?? "")
            calendars[index]["color"] = .string(params["color"] ?? "")
            return result(["calendar": .object(calendars[index])])
        case "subscriptions.remove":
            calendars.removeAll { $0["id"]?.string == params["calendar"] }
            return result(["calendar": .string(params["calendar"] ?? "")])
        default: return nil
        }
    }

    /// Proposals of a new time and forwards, as the engine keeps them: the owner's own proposal on
    /// the invitation, a guest's taken off once accepted (the meeting moved to it) or declined.
    private mutating func proposal(_ command: String, _ params: [String: String]) -> [JSONValue] {
        let id = params["id"] ?? ""
        guard let row = event(id) else { return [ScriptedEngine.error("not_found")] }
        switch command {
        case "calendar.propose":
            let answered = params["answer"] == "decline" ? "declined" : "tentative"
            var own: [String: JSONValue] = ["start": .string(params["start"] ?? ""), "end": .string(params["end"] ?? "")]
            if let occurrence = params["occurrence"] { own["occurrence"] = .string(occurrence) }
            change(id, ["response": .string(answered), "own_proposal": .object(own)])
            return result(["id": .string(id), "response": .string(answered), "sent": .bool(true)])
        case "calendar.forward":
            return result(["event": .object(row)])
        default:
            guard case .array(let proposals)? = row["proposals"], let found = proposals.firstIndex(where: {
                $0["guest"]?.string == params["guest"] && $0["occurrence"]?.string == params["occurrence"]
            }) else { return [ScriptedEngine.error("not_found")] }
            var left = proposals
            let taken = left.remove(at: found)
            change(id, ["proposals": .array(left)])
            guard command == "calendar.accept_proposal" else {
                return result(["id": .string(id), "response": .string(""), "sent": .bool(true)])
            }
            change(id, ["start": taken["start"] ?? .null, "end": taken["end"] ?? .null])
            return result(["event": .object(event(id) ?? [:])])
        }
    }

    /// The occurrences overlapping the window, of the calendars named (all when none are).
    private func listed(_ params: [String: String]) -> [[String: JSONValue]] {
        let from = params["from"].flatMap(Self.instant) ?? .distantPast
        let to = params["to"].flatMap(Self.instant) ?? .distantFuture
        let shown = params["calendars"].map { Set($0.split(separator: ",").map(String.init)) }
        let people = params["people"].map { Set($0.lowercased().split(separator: ",").map(String.init)) }
        return events.filter { row in
            guard shown?.contains(row["calendar"]?.string ?? "") ?? true, people.map({ Self.involves(row, $0) }) ?? true,
                let start = row["start"]?.string.flatMap(Self.instant), var end = row["end"]?.string.flatMap(Self.instant)
            else { return false }
            // An all-day event's end is its last day.
            if row["all_day"]?.bool == true { end = end.addingTimeInterval(86_400) }
            return start < to && end > from
        }
    }

    /// Whether one of `people` organises or attends the event, as `calendar.events` keeps them.
    private static func involves(_ row: [String: JSONValue], _ people: Set<String>) -> Bool {
        func email(_ value: JSONValue?) -> String? { (value?.string ?? value?["email"]?.string)?.lowercased() }
        if let organizer = email(row["organizer"]), people.contains(organizer) { return true }
        guard case .array(let guests)? = row["attendees"] else { return false }
        return guests.contains { email($0).map(people.contains) ?? false }
    }

    private func edit(_ params: [String: String]) -> [JSONValue] {
        let id = params["id"] ?? ""
        if let edit = edits[id] { return result(["edit": .object(edit)]) }
        guard let row = event(id) else { return [ScriptedEngine.error("not_found")] }
        var edit: [String: JSONValue] = [:]
        for key in ["calendar", "account", "title", "place", "notes", "reminder", "show_as", "private", "organizer",
            "attendees", "rule", "rule_parts", "series"] {
            if let value = row[key] { edit[key] = value }
        }
        edit["start"] = row["start"].flatMap(\.string).flatMap(Self.editTime).map(JSONValue.string)
        edit["end"] = row["end"].flatMap(\.string).flatMap(Self.editTime).map(JSONValue.string)
        return result(["edit": .object(edit)])
    }

    /// The editor's save: the event made or changed here at once, as the engine's store does before
    /// the server has it.
    private mutating func save(_ params: [String: String]) -> [JSONValue] {
        saves.append(params)
        guard let start = params["start"].flatMap(EditTime.init(text:)), let end = params["end"].flatMap(EditTime.init(text:))
        else { return [ScriptedEngine.error("resolve_failed")] }
        var fields: [String: JSONValue] = [
            "title": .string(params["title"] ?? ""), "place": .string(params["place"] ?? ""),
            "notes": .string(params["notes"] ?? ""), "start": .string(Self.listed(start)), "end": .string(Self.listed(end)),
            "all_day": .bool(Self.isDay(start)), "show_as": .string(params["show_as"] ?? "busy")
        ]
        // The repeat as the engine keeps it: what was saved in parts, given back in parts.
        if params["scope"] != "occurrence" {
            let parts = params["rule_parts"].flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
            fields["rule_parts"] = parts ?? .null
            fields["series"] = .bool(parts != nil)
        }
        if let id = params["id"] {
            guard let row = event(id) else { return [ScriptedEngine.error("not_found")] }
            edits[id] = nil
            change(id, fields)
            // Here at once; on the server once the queue sends it: it waits meanwhile.
            if let calendar = row["calendar"]?.string,
                let account = calendars.first(where: { $0["id"]?.string == calendar })?["account"]?.string {
                pending[account, default: 0] += 1
            }
            return result(["id": .string(id)])
        }
        let calendar = params["calendar"] ?? calendars.first { $0["default"]?.bool == true }?["id"]?.string ?? ""
        numbers += 1
        let id = "e\(numbers)"
        var row = fields
        row["id"] = .string(id)
        row["calendar"] = .string(calendar)
        row["status"] = .string("confirmed")
        row["editable"] = .bool(true)
        events.append(row)
        return result(["id": .string(id)])
    }

    /// A `rule_parts` param as the rule it is; nil for none.
    static func rule(_ parts: String?) -> RecurrenceRule? {
        parts.flatMap { try? JSONDecoder().decode(RecurrenceRule.self, from: Data($0.utf8)) }
    }

    private mutating func subscription(_ command: String, _ params: [String: String]) -> [JSONValue] {
        let address = params["address"] ?? ""
        guard address.hasPrefix("https://") || address.hasPrefix("webcal://") else {
            return [ScriptedEngine.error("resolve_failed")]
        }
        guard let feed = feeds[address] else {
            return [ScriptedEngine.error("subscription_failed", payload: .object(["failure": .string("unreachable")]))]
        }
        if command == "subscriptions.preview" {
            return result(["name": .string(feed.name), "events": .number(Double(feed.events))])
        }
        let name = params["name"] ?? feed.name
        let id = addCalendar(name, account: nil, color: params["color"] ?? "#8A8F98")
        return result(["calendar": .object(calendars.first { $0["id"]?.string == id } ?? [:])])
    }

    private func result(_ members: [String: JSONValue]) -> [JSONValue] {
        [ScriptedEngine.result(.object(members))]
    }

    private static func isDay(_ time: EditTime) -> Bool {
        if case .day = time { return true }
        return false
    }

    /// An edit time as a list gives it: a day, or the instant in UTC (a zoned or floating time read
    /// in UTC: enough for these tests).
    private static func listed(_ time: EditTime) -> String {
        switch time {
        case .day: return time.text
        case let .utc(instant): return instant.formatted(.iso8601)
        case let .floating(wall), let .zoned(wall, _):
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
            return (utc.date(from: wall) ?? .distantPast).formatted(.iso8601)
        }
    }

    /// A list's time as an edit time: a day as it is, an instant as a time in UTC.
    private static func editTime(_ text: String) -> String? {
        if text.count == 10 { return text }
        return instant(text).map { EditTime.utc($0).text }
    }

    static func instant(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle()) { return date }
        return try? Date(text, strategy: Date.ISO8601FormatStyle().year().month().day())
    }
}

extension JSONValue {
    /// A rule as the engine's JSON of it; null for none.
    static func of(_ rule: RecurrenceRule?) throws -> JSONValue {
        guard let rule else { return .null }
        return try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(rule))
    }
}
