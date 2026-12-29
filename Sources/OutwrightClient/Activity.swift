// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// What a piece of the engine's work is (protocol.md's activity `kind`).
public enum EngineWorkKind: Equatable, Hashable, Sendable {
    case sync, fetchAhead, search, queue, watch
    /// A kind a newer engine tells: kept, so the work still shows.
    case other(String)

    init(wire: String) {
        switch wire {
        case "sync": self = .sync
        case "fetch_ahead": self = .fetchAhead
        case "search": self = .search
        case "queue": self = .queue
        case "watch": self = .watch
        default: self = .other(wire)
        }
    }
}

/// What a piece of the engine's work waits on (protocol.md's activity `waiting`).
public enum EngineWait: Equatable, Hashable, Sendable {
    case server, connection, backoff, network, setting
    /// The server refused the account's sign-in: nothing is asked of it until the owner acts.
    case signIn
    /// Only the owner can set it going again (the organization blocks the mail, or the server can't be
    /// reached safely or doesn't exist): nothing is asked of it until the owner acts.
    case owner
    /// A wait a newer engine tells: kept, so the work still shows as waiting.
    case other(String)

    init(wire: String) {
        switch wire {
        case "server": self = .server
        case "connection": self = .connection
        case "backoff": self = .backoff
        case "network": self = .network
        case "setting": self = .setting
        case "sign_in": self = .signIn
        case "owner": self = .owner
        default: self = .other(wire)
        }
    }
}

/// The part of an account a piece of work is in when it is in no one folder (protocol.md's activity
/// `area`).
public enum EngineWorkArea: Equatable, Hashable, Sendable {
    /// Its folder list.
    case folders
    case calendar, contacts
    /// Its mail moving between IMAP and JMAP.
    case mailProtocol
    /// An area a newer engine tells: kept, so the work still shows.
    case other(String)

    init(wire: String) {
        switch wire {
        case "folders": self = .folders
        case "calendar": self = .calendar
        case "contacts": self = .contacts
        case "protocol": self = .mailProtocol
        default: self = .other(wire)
        }
    }
}

/// One piece of the engine's work for an account, running or waiting now.
public struct EngineWork: Equatable, Hashable, Sendable, Decodable {
    public var kind: EngineWorkKind
    /// The folder the work is in, by its engine id; nil for work in no one folder.
    public var folder: String?
    /// The part of the account the work is in when it is in no one folder; nil when not told.
    public var area: EngineWorkArea?
    /// How far it has got, counted in messages (changes, for the queue); total 0 when not known.
    public var done: Int
    public var total: Int
    /// Its rate over the last minute; 0 until it has run that long.
    public var perMinute: Int
    /// What it waits on while it cannot go on; nil while it runs.
    public var waiting: EngineWait?
    /// The sync the owner's opening of the folder started, which the folder's list shows.
    public var opened: Bool

    /// What the owner is shown it waits on: nil while it runs, and while it only waits its turn for
    /// one of the account's connections, which is work under way to the owner.
    public var shownWait: EngineWait? {
        waiting == .connection ? nil : waiting
    }

    public init(
        kind: EngineWorkKind, folder: String? = nil, area: EngineWorkArea? = nil, done: Int = 0, total: Int = 0,
        perMinute: Int = 0, waiting: EngineWait? = nil, opened: Bool = false
    ) {
        self.kind = kind
        self.folder = folder
        self.area = area
        self.done = done
        self.total = total
        self.perMinute = perMinute
        self.waiting = waiting
        self.opened = opened
    }

    enum CodingKeys: String, CodingKey {
        case kind, folder, area, done, total, waiting, opened
        case perMinute = "per_minute"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        kind = EngineWorkKind(wire: try row.decode(String.self, forKey: .kind))
        folder = try row.decodeIfPresent(String.self, forKey: .folder).flatMap { $0.isEmpty ? nil : $0 }
        let area = try row.decodeIfPresent(String.self, forKey: .area) ?? ""
        self.area = area.isEmpty ? nil : EngineWorkArea(wire: area)
        // Counts from outside are clamped: a negative one is none.
        done = max(0, try row.decodeIfPresent(Int.self, forKey: .done) ?? 0)
        total = max(0, try row.decodeIfPresent(Int.self, forKey: .total) ?? 0)
        perMinute = max(0, try row.decodeIfPresent(Int.self, forKey: .perMinute) ?? 0)
        let wait = try row.decodeIfPresent(String.self, forKey: .waiting) ?? ""
        waiting = wait.isEmpty ? nil : EngineWait(wire: wait)
        opened = try row.decodeIfPresent(Bool.self, forKey: .opened) ?? false
    }
}

/// The engine's work for one account now, as the activity broadcast tells it: none is an account
/// at rest.
public struct AccountActivity: Equatable, Sendable, Decodable {
    /// The most pieces read from one broadcast: a hostile engine cannot grow the list without end.
    static let maxPieces = 64

    public var account: String
    public var work: [EngineWork]

    public init(account: String, work: [EngineWork]) {
        self.account = account
        self.work = work
    }

    enum CodingKeys: String, CodingKey { case account, work }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        account = try row.decode(String.self, forKey: .account)
        work = Array((try row.decodeIfPresent([EngineWork].self, forKey: .work) ?? []).prefix(Self.maxPieces))
    }
}

extension Int {
    /// The sum, held at the largest Int rather than overflowing.
    func addingClamped(_ other: Int) -> Int {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? .max : sum
    }
}
