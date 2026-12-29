// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// Where an account's sync stands, as the `sync` broadcast tells it (protocol.md, Engine → client:
/// broadcasts).
public enum EngineSyncState: String, Sendable, Equatable, Codable {
    case syncing, synced, offline, error
    case signInNeeded = "sign_in_needed"
}

/// How an account's sync stands: its state (nil before the first sync has told one, or one this
/// client does not know), how many of its changes wait to reach its server, and the part of the
/// account failing now (`mail`, `contacts` or `calendar`) with the failure's code, both "" for
/// none (`accounts.list` gives them; the `sync` broadcast does not).
public struct AccountSync: Sendable, Equatable, Decodable {
    public var state: EngineSyncState?
    public var pending: Int
    public var area: String
    public var code: String
    /// When the account's last sync with the server ended; nil before the first.
    public var syncedAt: Date?

    public init(state: EngineSyncState?, pending: Int, area: String = "", code: String = "", syncedAt: Date? = nil) {
        self.state = state
        self.pending = pending
        self.area = area
        self.code = code
        self.syncedAt = syncedAt
    }

    enum CodingKeys: String, CodingKey {
        case state, pending, area, code
        case syncedAt = "synced_at"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A state a newer engine tells is not one this client can show: none rather than no list.
        let text = try container.decodeIfPresent(String.self, forKey: .state)
        state = text.flatMap(EngineSyncState.init(rawValue:))
        pending = max(0, try container.decodeIfPresent(Int.self, forKey: .pending) ?? 0)
        area = try container.decodeIfPresent(String.self, forKey: .area) ?? ""
        code = try container.decodeIfPresent(String.self, forKey: .code) ?? ""
        // A time that cannot be read is none: the details leave out "Last checked".
        let ended = try container.decodeIfPresent(String.self, forKey: .syncedAt)
        syncedAt = ended.flatMap { try? Date($0, strategy: .iso8601) }
    }
}

/// One account of `accounts.list`: its opaque id, name, address, provider, colour and how its sync
/// stands. An account an add or a sign-in answers has not synced yet: its sync is none.
public struct EngineAccount: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    /// What the account is called: the owner's name for it, else its domain's (`defaultName`).
    public var name: String
    public var defaultName: String
    /// The name its mail goes out under.
    public var senderName: String
    /// The owner's initials for its badge; empty, the badge takes its name's.
    public var initials: String
    public var address: String
    public var provider: String
    /// The account's colour, 0 to 7.
    public var color: Int
    public var sync: AccountSync
    /// The extra addresses the account sends from, beside `address`.
    public var senders: [EngineSender]
    /// What needs the owner's attention about the account now, as the engine holds it; nil from a
    /// daemon from before it listed any (not "nothing": it did not say).
    public var attention: [EngineAttention]?
    /// Turned off on this device (`accounts.set_off`): held, in Settings, but not synced or shown here.
    public var off: Bool

    public init(
        id: String, name: String, defaultName: String = "", senderName: String = "", initials: String = "",
        address: String, provider: String, color: Int = 0, sync: AccountSync, senders: [EngineSender] = [],
        attention: [EngineAttention]? = [], off: Bool = false
    ) {
        self.id = id
        self.name = name
        self.defaultName = defaultName
        self.senderName = senderName
        self.initials = initials
        self.address = address
        self.provider = provider
        self.color = color
        self.sync = sync
        self.senders = senders
        self.attention = attention
        self.off = off
    }

    enum CodingKeys: String, CodingKey {
        case id, name, defaultName = "default_name", senderName = "sender_name", initials, address, provider, color
        case sync, senders, attention, off
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.decode(String.self, forKey: .id)
        name = try row.decodeIfPresent(String.self, forKey: .name) ?? ""
        defaultName = try row.decodeIfPresent(String.self, forKey: .defaultName) ?? ""
        senderName = try row.decodeIfPresent(String.self, forKey: .senderName) ?? ""
        initials = try row.decodeIfPresent(String.self, forKey: .initials) ?? ""
        address = try row.decodeIfPresent(String.self, forKey: .address) ?? ""
        provider = try row.decodeIfPresent(String.self, forKey: .provider) ?? ""
        color = AccountColor.clamped(try row.decodeIfPresent(Int.self, forKey: .color) ?? 0)
        sync = try row.decodeIfPresent(AccountSync.self, forKey: .sync) ?? AccountSync(state: nil, pending: 0)
        senders = (try? row.decodeIfPresent([EngineSender].self, forKey: .senders)) ?? []
        attention = row.contains(.attention) ? (try? row.decode([EngineAttention].self, forKey: .attention)) ?? [] : nil
        off = (try? row.decodeIfPresent(Bool.self, forKey: .off)) ?? false
    }
}

/// One thing that needs the owner's attention about an account (`accounts.list`'s `attention`):
/// what it is (`id`, stable per source and kind, such as `mail.failed`), a failure's code and how it
/// stands, and its moment where it has one. No one's text.
public struct EngineAttention: Sendable, Equatable, Hashable, Decodable {
    public var id: String
    public var code: String
    /// How the failure stands, where the item is one.
    public var failure: FailureClass
    public var retryable: Bool { failure == .passing }
    /// Its moment (the wire's `at`), where it has one.
    public var moment: Date?

    public init(id: String, code: String = "", failure: FailureClass = .none, moment: Date? = nil) {
        self.id = id
        self.code = code
        self.failure = failure
        self.moment = moment
    }

    enum CodingKeys: String, CodingKey {
        case id, code, retryable
        case failure = "class"
        case moment = "at"
    }

    public init(from decoder: any Decoder) throws {
        let item = try decoder.container(keyedBy: CodingKeys.self)
        id = try item.decode(String.self, forKey: .id)
        code = try item.decodeIfPresent(String.self, forKey: .code) ?? ""
        failure = FailureClass.decoded(
            try item.decodeIfPresent(String.self, forKey: .failure),
            retryable: try item.decodeIfPresent(Bool.self, forKey: .retryable) ?? false, code: code)
        // A moment that cannot be read is none.
        moment = (try item.decodeIfPresent(String.self, forKey: .moment)).flatMap { try? Date($0, strategy: .iso8601) }
    }
}

/// One of an account's extra addresses as `accounts.list` names it.
public struct EngineSender: Sendable, Equatable, Decodable {
    public var address: String
    public var name: String

    public init(address: String, name: String = "") {
        self.address = address
        self.name = name
    }

    enum CodingKeys: String, CodingKey { case address, name }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        address = try row.decode(String.self, forKey: .address)
        name = try row.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
}

/// The colours an account takes.
enum AccountColor {
    static let count = 8

    /// A colour the engine gave, kept within the eight.
    static func clamped(_ color: Int) -> Int { min(max(color, 0), count - 1) }
}

private struct AccountList: Decodable, Sendable {
    let accounts: [EngineAccount]
    let leaving: [EngineLeavingAccount]

    enum CodingKeys: String, CodingKey { case accounts, leaving }

    init(from decoder: any Decoder) throws {
        let answer = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try answer.decode([EngineAccount].self, forKey: .accounts)
        // An engine from before removals could be cut off sends none.
        leaving = (try? answer.decodeIfPresent([EngineLeavingAccount].self, forKey: .leaving)) ?? []
    }
}

/// The engine's accounts (`accounts.list`), and apart from them the accounts being removed.
public struct EngineAccountList: Sendable, Equatable {
    public let accounts: [EngineAccount]
    public let leaving: [EngineLeavingAccount]
}

/// An account being removed (`accounts.list`'s `leaving`): no longer among the accounts, its mail
/// still being deleted. `progress` is how many of its messages are deleted, of all it had.
public struct EngineLeavingAccount: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let address: String
    public let progress: RemoveProgress

    enum CodingKeys: String, CodingKey { case id, address, deleted, total }

    public init(id: String, address: String, progress: RemoveProgress) {
        self.id = id
        self.address = address
        self.progress = progress
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.decode(String.self, forKey: .id)
        address = try row.decodeIfPresent(String.self, forKey: .address) ?? ""
        // Within reason whatever the engine says: none below nothing, none deleted past all.
        let total = max(0, try row.decodeIfPresent(Int.self, forKey: .total) ?? 0)
        let deleted = min(max(0, try row.decodeIfPresent(Int.self, forKey: .deleted) ?? 0), total)
        progress = RemoveProgress(deleted: deleted, total: total)
    }
}

private struct Removed: Decodable, Sendable {
    let id: String
}

/// How far removing an account has got: its messages deleted so far, of all it had.
public struct RemoveProgress: Decodable, Sendable, Equatable {
    public let deleted: Int
    public let total: Int

    public init(deleted: Int, total: Int) {
        self.deleted = deleted
        self.total = total
    }
}

extension EngineClient {
    /// Every account, in the owner's order (`accounts.list`).
    public func accounts() async throws(ClientError) -> [EngineAccount] {
        try await accountList().accounts
    }

    /// Every account, in the owner's order, and the accounts being removed (`accounts.list`).
    public func accountList() async throws(ClientError) -> EngineAccountList {
        let list = try await call("accounts.list", as: AccountList.self).value
        return EngineAccountList(accounts: list.accounts, leaving: list.leaving)
    }

    /// Removes the account and everything kept of it (`accounts.remove`). `progress` hears how far
    /// the deletion of its mail has got; `ask` answers what a module of the engine asks first.
    public func removeAccount(
        _ id: String, progress: (@Sendable (RemoveProgress) -> Void)? = nil, ask: AskHandler? = nil
    ) async throws(ClientError) {
        var told: (@Sendable (EngineEvent) -> Void)?
        if let progress {
            told = { event in
                guard event.type == "progress", let step = event.payload?.decode(RemoveProgress.self) else { return }
                progress(step)
            }
        }
        _ = try await call("accounts.remove", ["id": id], as: Removed.self, progress: told, ask: ask)
    }

    /// Drops what is kept of the account's mail, calendars and contacts and has all of it
    /// downloaded again from the server (`accounts.reset`); the account and its settings stay.
    /// `progress` hears how far the deletion of its mail has got.
    public func resetAccount(
        _ id: String, progress: (@Sendable (RemoveProgress) -> Void)? = nil
    ) async throws(ClientError) {
        _ = try await call("accounts.reset", ["id": id], as: Removed.self) { event in
            guard let progress, event.type == "progress", let step = event.payload?.decode(RemoveProgress.self) else {
                return
            }
            progress(step)
        }
    }
}
