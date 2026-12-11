// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// What `sync.refresh` brings in step (protocol.md, Sync).
public enum RefreshArea: String, Sendable, Equatable {
    /// Every folder's mail, then the calendars and contacts (and the subscribed calendars, with no
    /// account named).
    case all
    /// What a list shows: the folder named, else every Inbox.
    case shown
    case mail, calendars, contacts, subscriptions
}

/// How one account a refresh covered stands once it has ended.
public struct AccountStanding: Sendable, Equatable, Decodable {
    public var id: String
    public var sync: AccountSync

    public init(id: String, sync: AccountSync) {
        self.id = id
        self.sync = sync
    }

    public init(from decoder: any Decoder) throws {
        id = try decoder.container(keyedBy: Key.self).decode(String.self, forKey: .id)
        sync = try AccountSync(from: decoder)
    }

    private enum Key: String, CodingKey { case id }
}

private struct Refreshed: Decodable, Sendable {
    let accounts: [AccountStanding]
}

private struct Zone: Decodable, Sendable {
    let zone: String
}

/// An answer this client reads nothing of.
private struct Nothing: Decodable, Sendable {}

extension EngineClient {
    /// Brings `area` in step now and answers once it is, with how each account it covered stands
    /// (`sync.refresh`); with `wait` false it answers as soon as the refresh has started, with how
    /// each stands then, and the broadcasts tell the rest. A daemon from before `wait` (its catalog
    /// lists no such param) is asked as before, and answers once the area is in step.
    public func refresh(area: RefreshArea = .all, account: String? = nil, folder: String? = nil, wait: Bool = true)
        async throws(ClientError) -> [AccountStanding] {
        var params = ["area": area.rawValue]
        if let account { params["account"] = account }
        if let folder { params["folder"] = folder }
        if !wait, try await takes("wait", in: "sync.refresh") { params["wait"] = "no" }
        return try await call("sync.refresh", params, as: Refreshed.self).value.accounts
    }

    /// The device is on another network: every Inbox is watched again on a new connection.
    public func networkChanged() async throws(ClientError) {
        _ = try await call("sync.network_changed", as: Nothing.self)
    }

    /// Whether the device's connection is metered (mobile data, a hotspot, Low Data Mode): on one,
    /// the engine downloads mail ahead only when the owner allows it (`sync.metered`).
    public func connectionMetered(_ metered: Bool) async throws(ClientError) {
        _ = try await call("sync.metered", ["metered": metered ? "yes" : "no"], as: Nothing.self)
    }

    /// A new day began: the events are laid out for it, and the reminders follow.
    public func dayChanged() async throws(ClientError) {
        _ = try await call("sync.day_changed", as: Nothing.self)
    }

    /// The device is in the time zone of this IANA name: the events are laid out in it. Answers
    /// the zone the engine took.
    @discardableResult
    public func zoneChanged(_ zone: String) async throws(ClientError) -> String {
        try await call("sync.zone_changed", ["zone": zone], as: Zone.self).value.zone
    }

    /// The phone shows reminders differently now (Do Not Disturb began or ended): every planned
    /// reminder is handed to it again (`sync.reminders_again`).
    public func remindersAgain() async throws(ClientError) {
        _ = try await call("sync.reminders_again", as: Nothing.self)
    }

    /// Whether the owner allows the daemon's own notifications (`notifications.status`): the Mac's,
    /// where the daemon shows new mail and reminders itself.
    public func notificationsAllowed() async throws(ClientError) -> Bool {
        try await call("notifications.status", as: NotificationsAllowed.self).value.allowed
    }
}

/// `notifications.status`'s answer.
struct NotificationsAllowed: Decodable, Sendable {
    var allowed: Bool
}
