// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// How push stands for one account (`push.status`), from what the device holds: whether its server
/// offers push is asked only by switching it on.
public struct PushAccountStatus: Sendable, Hashable, Decodable {
    public var account: String
    public var isEnabled: Bool
    /// The setup guide of the method the last switch on tried; nil for none.
    public var guide: String?
    /// The account's push address, issued or on; nil for none. Untrusted text.
    public var address: String?
    /// Push is on through that address.
    public var isAddressActive: Bool
    /// The address was dropped since it was last handed out.
    public var isAddressDropped: Bool
    /// Whether push wakes the phone for the alerting folders too, not the Inbox alone.
    public var coversFolders: Bool = false

    public init(
        account: String, isEnabled: Bool, guide: String?, address: String?,
        isAddressActive: Bool, isAddressDropped: Bool
    ) {
        self.account = account
        self.isEnabled = isEnabled
        self.guide = guide
        self.address = address
        self.isAddressActive = isAddressActive
        self.isAddressDropped = isAddressDropped
    }

    enum CodingKeys: String, CodingKey {
        case account, isEnabled = "enabled", guide, address
        case isAddressActive = "address_active", isAddressDropped = "address_dropped", coversFolders = "folders"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        let text = { (key: CodingKeys) throws -> String? in
            let value = try row.decodeIfPresent(String.self, forKey: key) ?? ""
            return value.isEmpty ? nil : value
        }
        let flag = { (key: CodingKeys) throws -> Bool in try row.decodeIfPresent(Bool.self, forKey: key) ?? false }
        account = try row.decode(String.self, forKey: .account)
        isEnabled = try flag(.isEnabled)
        guide = try text(.guide)
        address = try text(.address)
        isAddressActive = try flag(.isAddressActive)
        isAddressDropped = try flag(.isAddressDropped)
        coversFolders = try flag(.coversFolders)
    }
}

/// Whether this build offers push, and how it stands for each account (`push.status`).
public struct PushStatus: Sendable, Hashable, Decodable {
    public var isOffered: Bool
    public var accounts: [PushAccountStatus]

    public init(isOffered: Bool, accounts: [PushAccountStatus]) {
        self.isOffered = isOffered
        self.accounts = accounts
    }

    /// The account's row; nil when the status names it not.
    public func account(_ id: String) -> PushAccountStatus? {
        accounts.first { $0.account == id }
    }

    enum CodingKeys: String, CodingKey { case isOffered = "offered", accounts }

    public init(from decoder: any Decoder) throws {
        let status = try decoder.container(keyedBy: CodingKeys.self)
        isOffered = try status.decodeIfPresent(Bool.self, forKey: .isOffered) ?? false
        accounts = try status.decodeIfPresent([PushAccountStatus].self, forKey: .accounts) ?? []
    }
}

private struct PushSwitched: Decodable, Sendable {
    let enabled: Bool
}

private struct PushAddress: Decodable, Sendable {
    let address: String
}

/// What a push brought (`push.received`): the account its subscription is for (empty when no
/// account has it), why it came to what it did (the journal's why) and the new mail to notify
/// about, oldest first.
public struct PushReceived: Sendable, Equatable, Decodable {
    /// The why of a push the engine could not handle at all.
    public static let serverFailed = "serverFailed"

    public var account: String
    public var isKnown: Bool
    public var why: String
    public var notices: [MailNotice]

    public init(account: String, isKnown: Bool, why: String, notices: [MailNotice]) {
        self.account = account
        self.isKnown = isKnown
        self.why = why
        self.notices = notices
    }

    enum CodingKeys: String, CodingKey { case account, isKnown = "known", why, notices }

    public init(from decoder: any Decoder) throws {
        let answer = try decoder.container(keyedBy: CodingKeys.self)
        account = try answer.decodeIfPresent(String.self, forKey: .account) ?? ""
        isKnown = try answer.decodeIfPresent(Bool.self, forKey: .isKnown) ?? false
        why = try answer.decodeIfPresent(String.self, forKey: .why) ?? Self.serverFailed
        notices = try answer.decodeIfPresent([MailNotice].self, forKey: .notices) ?? []
    }
}

/// An answer this client reads nothing of.
private struct PushDone: Decodable, Sendable {}

/// `push.included`'s answer: `changed` is left out by an engine older than it.
private struct PushIncluded: Decodable, Sendable {
    let included: Bool
    let changed: Bool?
}

/// What `push.renew` answers: `deferred` when something could not be checked or restored yet,
/// `retry_at` when an account waiting after a failure may be tried again.
private struct PushRenewed: Decodable, Sendable {
    let deferred: Bool?
    let retryAt: String?

    enum CodingKeys: String, CodingKey {
        case deferred
        case retryAt = "retry_at"
    }
}

/// How a push renewal ended: whether the engine finished (false: it is to be asked again soon), and
/// when an account waiting after a failure may be tried again (nil for none).
public struct PushRenewal: Sendable, Equatable {
    public let finished: Bool
    public let retryAt: Date?

    public init(finished: Bool, retryAt: Date? = nil) {
        self.finished = finished
        self.retryAt = retryAt
    }
}

extension EngineClient {
    /// Whether push is offered, and how it stands for the account or every one (`push.status`).
    public func pushStatus(account: String? = nil) async throws(ClientError) -> PushStatus {
        var params: [String: String] = [:]
        if let account { params["account"] = account }
        return try await call("push.status", params, as: PushStatus.self).value
    }

    /// Gives the engine this launch's APNs device token (`push.token`).
    public func setPushToken(_ token: Data) async throws(ClientError) {
        _ = try await call("push.token", ["token": token.base64EncodedString()], as: PushDone.self)
    }

    /// Tells the engine whether push is included for the owner (`push.included`): its renewal sets
    /// push up again for a switched-on account only where it is. Answers whether that changed what
    /// the engine kept; an older engine that does not say counts as changed.
    @discardableResult
    public func setPushIncluded(_ included: Bool) async throws(ClientError) -> Bool {
        try await call("push.included", ["included": included ? "yes" : "no"], as: PushIncluded.self).value
            .changed ?? true
    }

    /// Switches the account's push on (`push.enable`); answers whether it is on. With `wait` false
    /// the engine keeps the wish and answers it at once (`true`), and says how it went by the `push`
    /// broadcast (`EngineEvent.pushChanges`).
    @discardableResult
    public func enablePush(account: String, wait: Bool = true) async throws(ClientError) -> Bool {
        try await call("push.enable", Self.pushSwitchParams(account, wait: wait), as: PushSwitched.self).value.enabled
    }

    /// Switches the account's push off (`push.disable`); answers whether it is still on. With `wait`
    /// false the engine keeps the wish and answers it at once (`false`), and says how it went by the
    /// `push` broadcast.
    @discardableResult
    public func disablePush(account: String, wait: Bool = true) async throws(ClientError) -> Bool {
        try await call("push.disable", Self.pushSwitchParams(account, wait: wait), as: PushSwitched.self).value.enabled
    }

    private static func pushSwitchParams(_ account: String, wait: Bool) -> [String: String] {
        var params = ["account": account]
        if !wait { params["wait"] = "no" }
        return params
    }

    /// Keeps the device and every subscription alive with the relay and the servers, and sets push up
    /// again where it went (`push.renew`); answers whether the engine finished (false when it deferred
    /// something: no token from APNs yet, the relay or a mail server not answering) and when an
    /// account waiting after a failure may be tried again.
    @discardableResult
    public func renewPush() async throws(ClientError) -> PushRenewal {
        let answer = try await call("push.renew", as: PushRenewed.self).value
        let retryAt = answer.retryAt.flatMap { ISO8601DateFormatter().date(from: $0) }
        return PushRenewal(finished: answer.deferred != true, retryAt: retryAt)
    }

    /// Hands out the account's push address, or joins one a sender already posts to
    /// (`push.address`).
    public func pushAddress(account: String, join: String? = nil) async throws(ClientError) -> String {
        var params = ["account": account]
        if let join, !join.isEmpty { params["join"] = join }
        return try await call("push.address", params, as: PushAddress.self).value.address
    }

    /// Fetches the pushed account's new mail for the notification extension, spending at most
    /// `budget` (`push.received`).
    public func pushReceived(payload: Data, budget: Duration) async throws(ClientError) -> PushReceived {
        let millis = budget.components.seconds * 1000 + budget.components.attoseconds / 1_000_000_000_000_000
        let params = ["payload": payload.base64EncodedString(), "budget_ms": String(max(millis, 1))]
        return try await call("push.received", params, as: PushReceived.self).value
    }

    /// Notes in the journal what a push's notification showed (`details` or `plain`) and why
    /// (`push.shown`).
    public func notePushShown(payload: Data, why: String, shown: String) async throws(ClientError) {
        let params = ["payload": payload.base64EncodedString(), "why": why, "shown": shown]
        _ = try await call("push.shown", params, as: PushDone.self)
    }

    /// Ends the account's push address (`push.address_remove`).
    public func removePushAddress(account: String) async throws(ClientError) {
        _ = try await call("push.address_remove", ["account": account], as: PushDone.self)
    }
}

/// What `push.import_registry` kept.
public struct PushRegistryImported: Sendable, Equatable, Decodable {
    public var registrations: Int
    public var issued: Int
    public var skipped: Int

    public init(registrations: Int, issued: Int, skipped: Int) {
        self.registrations = registrations
        self.issued = issued
        self.skipped = skipped
    }
}

extension EngineClient {
    /// The phone's handover hands the Swift engine's push registry over (`push.import_registry`):
    /// given whole when it fits one piece, else by `transfer.upload`.
    @discardableResult
    public func importPushRegistry(_ registry: Data) async throws(ClientError) -> PushRegistryImported {
        var params: [String: String] = [:]
        if registry.count <= Self.uploadPiece {
            params["data"] = registry.base64EncodedString()
        } else {
            params["upload"] = try await upload(registry)
        }
        return try await call("push.import_registry", params, as: PushRegistryImported.self).value
    }
}

/// How an account's push stands as the `push` broadcast tells it.
public enum PushState: Sendable, Equatable {
    /// The switch is on its way.
    case pending
    /// Push is on.
    case enabled
    /// Push is off.
    case disabled
    /// The switch failed, with the failure's code when it has one (`push_limit`, `push_not_set_up`, …).
    case failed(code: String?)
}

/// One account's push changed, from the `push` broadcast.
public struct PushChange: Sendable, Equatable {
    public let account: String
    public let state: PushState

    public init(account: String, state: PushState) {
        self.account = account
        self.state = state
    }
}

extension EngineEvent {
    /// The accounts a `push` broadcast tells of; none for any other event. An entry without an id or
    /// with a state unknown here is left out, and a field unknown here is ignored.
    public var pushChanges: [PushChange] {
        guard type == "push", case .array(let entries)? = payload?["accounts"] else { return [] }
        return entries.compactMap { entry in
            guard let id = entry["id"]?.string, !id.isEmpty, let state = entry["state"]?.string else { return nil }
            switch state {
            case "pending": return PushChange(account: id, state: .pending)
            case "on": return PushChange(account: id, state: .enabled)
            case "off": return PushChange(account: id, state: .disabled)
            case "failed":
                let code = entry["code"]?.string
                return PushChange(account: id, state: .failed(code: code?.isEmpty == false ? code : nil))
            default: return nil
            }
        }
    }
}
