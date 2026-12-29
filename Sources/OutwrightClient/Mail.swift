// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// A mailbox as the engine answers it: a display name (someone else's text, nil when none) and an
/// address (protocol.md, The commands).
public struct MailAddress: Sendable, Hashable, Codable {
    public var name: String?
    public var email: String

    public init(name: String? = nil, email: String) {
        self.name = name
        self.email = email
    }

    enum CodingKeys: String, CodingKey { case name, email }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decodeIfPresent(String.self, forKey: .name)
        self.name = name?.isEmpty == true ? nil : name
        email = try container.decodeIfPresent(String.self, forKey: .email) ?? ""
    }
}

/// An Inbox message's Focused or Other.
public enum MailFocus: String, Sendable, Equatable, Codable {
    case focused, other
}

/// One message as a list shows it (a `mail.search`, `mail.rows` or `mail.thread` row, or a
/// `mail.list` row with its thread's count). Every id is the engine's opaque text.
public struct MailRow: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    public var thread: String
    public var account: String
    public var folder: String
    public var date: Date
    public var from: MailAddress
    public var to: [MailAddress]
    /// How many addresses `to` leaves out.
    public var toMore: Int
    public var subject: String
    public var preview: String
    public var unread: Bool
    public var flagged: Bool
    public var hasAttachments: Bool
    public var focus: MailFocus?
    public var invitation: Bool
    public var protected: Bool
    public var decrypted: Bool
    public var notSent: NotSentReason?
    /// In a list, how many of its thread's messages the list's folder holds; 1 elsewhere.
    public var threadCount: Int

    public init(
        id: String, thread: String, account: String, folder: String, date: Date, from: MailAddress,
        to: [MailAddress] = [], toMore: Int = 0, subject: String = "", preview: String = "", unread: Bool = false,
        flagged: Bool = false, hasAttachments: Bool = false, focus: MailFocus? = nil, invitation: Bool = false,
        protected: Bool = false, decrypted: Bool = false, notSent: NotSentReason? = nil, threadCount: Int = 1
    ) {
        self.id = id
        self.thread = thread
        self.account = account
        self.folder = folder
        self.date = date
        self.from = from
        self.to = to
        self.toMore = toMore
        self.subject = subject
        self.preview = preview
        self.unread = unread
        self.flagged = flagged
        self.hasAttachments = hasAttachments
        self.focus = focus
        self.invitation = invitation
        self.protected = protected
        self.decrypted = decrypted
        self.notSent = notSent
        self.threadCount = threadCount
    }

    enum CodingKeys: String, CodingKey {
        case id, thread, account, folder, date, from, to, subject, preview, unread, flagged, focus, invitation
        case protected, decrypted
        case toMore = "to_more", hasAttachments = "has_attachments", notSent = "not_sent"
        case threadCount = "thread_count"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.decode(String.self, forKey: .id)
        thread = try row.decodeIfPresent(String.self, forKey: .thread) ?? ""
        account = try row.decodeIfPresent(String.self, forKey: .account) ?? ""
        folder = try row.decodeIfPresent(String.self, forKey: .folder) ?? ""
        date = EngineDate.parse(try row.decodeIfPresent(String.self, forKey: .date) ?? "") ?? .distantPast
        from = try row.decodeIfPresent(MailAddress.self, forKey: .from) ?? MailAddress(email: "")
        to = try row.decodeIfPresent([MailAddress].self, forKey: .to) ?? []
        toMore = max(0, try row.decodeIfPresent(Int.self, forKey: .toMore) ?? 0)
        subject = try row.decodeIfPresent(String.self, forKey: .subject) ?? ""
        preview = try row.decodeIfPresent(String.self, forKey: .preview) ?? ""
        unread = try row.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        flagged = try row.decodeIfPresent(Bool.self, forKey: .flagged) ?? false
        hasAttachments = try row.decodeIfPresent(Bool.self, forKey: .hasAttachments) ?? false
        focus = (try row.decodeIfPresent(String.self, forKey: .focus)).flatMap(MailFocus.init(rawValue:))
        invitation = try row.decodeIfPresent(Bool.self, forKey: .invitation) ?? false
        protected = try row.decodeIfPresent(Bool.self, forKey: .protected) ?? false
        decrypted = try row.decodeIfPresent(Bool.self, forKey: .decrypted) ?? false
        notSent = (try row.decodeIfPresent(String.self, forKey: .notSent)).map {
            NotSentReason(rawValue: $0) ?? .unknown
        }
        threadCount = max(1, try row.decodeIfPresent(Int.self, forKey: .threadCount) ?? 1)
    }
}

/// An attachment `mail.files` found: its message, its index there (what `mail.attachment` takes)
/// and what it is (the sender's words).
public struct MailFile: Sendable, Equatable, Decodable {
    public var message: MailRow
    public var index: Int
    public var name: String
    public var type: String
    public var size: Int

    public init(message: MailRow, index: Int, name: String, type: String, size: Int) {
        self.message = message
        self.index = index
        self.name = name
        self.type = type
        self.size = size
    }

    enum CodingKeys: String, CodingKey { case message, index, name, type, size }

    public init(from decoder: any Decoder) throws {
        let file = try decoder.container(keyedBy: CodingKeys.self)
        message = try file.decode(MailRow.self, forKey: .message)
        index = try file.decode(Int.self, forKey: .index)
        name = try file.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try file.decodeIfPresent(String.self, forKey: .type) ?? ""
        size = max(0, try file.decodeIfPresent(Int.self, forKey: .size) ?? 0)
    }
}

/// What a change did to one message: done, or failed with its code.
public struct MailOutcome: Sendable, Equatable, Decodable {
    public var id: String
    public var outcome: String
    public var code: String?

    public init(id: String, outcome: String, code: String? = nil) {
        self.id = id
        self.outcome = outcome
        self.code = code
    }

    public var isOK: Bool { outcome == "ok" }
}

/// Which of the Inbox's mail a list shows: all of it, Focused or Other.
public enum MailListFocus: String, Sendable, Hashable {
    case all, focused, other
}

/// What a list keeps: all of it, the unread, the flagged or the mail with files.
public enum MailListFilter: String, Sendable, Hashable {
    case all, unread, flagged, attachments
}

/// A change to messages, made here at once and on the server through the queue.
/// What a report tells the server of a message.
public enum MailReport: String, Sendable { case junk, phishing, notJunk }

public enum MailChange: Sendable, Equatable {
    case read([String], Bool)
    case flagged([String], Bool)
    /// To a folder of the messages' account, by its id.
    case move([String], folder: String)
    case archive([String])
    /// To the Trash, and from the Trash for good.
    case delete([String])
    /// Junk or phishing (to Junk), or not junk (to the Inbox), told to the server.
    case report([String], MailReport)
    /// Blocks each message's sender on its account from now on, the message to Junk as junk.
    case block([String])

    /// The messages it changes.
    public var ids: [String] {
        switch self {
        case let .read(ids, _), let .flagged(ids, _), let .move(ids, _), let .archive(ids), let .delete(ids),
            let .report(ids, _), let .block(ids): ids
        }
    }
}

/// A page of a list or search: its rows, and the cursor of the next while more remains.
public struct MailPage: Sendable, Equatable {
    public var rows: [MailRow]
    public var next: String?
    /// The messages a search on the servers brought in (`brought_in`), which
    /// `forgetFound` lets go again.
    public var broughtIn: [String]
    /// The accounts that ran out of time in a search on the servers (`timed_out`): what they
    /// found by then is in.
    public var timedOut: [String]
    /// The accounts whose servers could not be searched, not for the time limit (`failed`).
    public var failed: [String]

    public init(
        rows: [MailRow], next: String? = nil, broughtIn: [String] = [], timedOut: [String] = [], failed: [String] = []
    ) {
        self.rows = rows
        self.next = next
        self.broughtIn = broughtIn
        self.timedOut = timedOut
        self.failed = failed
    }
}

/// What a `mail` broadcast says changed in one folder (protocol.md, broadcasts).
public struct MailBroadcast: Sendable, Equatable, Decodable {
    public var account: String
    public var folder: String
    public var added: [String]
    public var changed: [String]
    public var removed: [String]
    public var threads: [String]
    public var unread: Int?

    public init(
        account: String, folder: String, added: [String] = [], changed: [String] = [], removed: [String] = [],
        threads: [String] = [], unread: Int? = nil
    ) {
        self.account = account
        self.folder = folder
        self.added = added
        self.changed = changed
        self.removed = removed
        self.threads = threads
        self.unread = unread
    }

    enum CodingKeys: String, CodingKey { case account, folder, added, changed, removed, threads, unread }

    public init(from decoder: any Decoder) throws {
        let event = try decoder.container(keyedBy: CodingKeys.self)
        account = try event.decodeIfPresent(String.self, forKey: .account) ?? ""
        folder = try event.decodeIfPresent(String.self, forKey: .folder) ?? ""
        added = try event.decodeIfPresent([String].self, forKey: .added) ?? []
        changed = try event.decodeIfPresent([String].self, forKey: .changed) ?? []
        removed = try event.decodeIfPresent([String].self, forKey: .removed) ?? []
        threads = try event.decodeIfPresent([String].self, forKey: .threads) ?? []
        unread = try event.decodeIfPresent(Int.self, forKey: .unread)
    }

    /// Every message it names.
    public var messages: Set<String> { Set(added + changed + removed) }
}

/// The engine's RFC 3339 times, with or without fractions of a second; nil for anything else.
public enum EngineDate {
    public static func parse(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(text, strategy: Date.ISO8601FormatStyle())
    }
}

private struct Rows: Decodable, Sendable {
    let messages: [MailRow]
}

private struct Outcomes: Decodable, Sendable {
    let results: [MailOutcome]
}

private struct Older: Decodable, Sendable {
    let more: Bool
}

private struct Words: Decodable, Sendable {
    let words: [String]
}

private struct Unread: Decodable, Sendable {
    let unread: Int
}

private struct Marked: Decodable, Sendable {
    let marked: Int
}

extension EngineClient {
    /// A page of a folder's list, or every Inbox's (`folder` nil), newest first, each thread one
    /// row (`mail.list`); `cursor` continues the page before.
    public func list(
        folder: String?, focus: MailListFocus = .all, filter: MailListFilter = .all, limit: Int? = nil,
        cursor: String? = nil
    ) async throws(ClientError) -> MailPage {
        var params: [String: String] = [:]
        if cursor == nil {
            if let folder { params["folder"] = folder }
            params["focus"] = focus.rawValue
            params["filter"] = filter.rawValue
            if let limit { params["limit"] = String(limit) }
        }
        let page = try await call("mail.list", params, cursor: cursor, as: Rows.self)
        return MailPage(rows: page.value.messages, next: page.next)
    }

    /// The rows of these threads still in the list (`mail.list` with `threads`): what a list
    /// fetches again for a broadcast.
    public func listThreads(
        _ threads: [String], folder: String?, focus: MailListFocus = .all, filter: MailListFilter = .all
    ) async throws(ClientError) -> [MailRow] {
        guard !threads.isEmpty else { return [] }
        var params = ["threads": threads.joined(separator: ","), "focus": focus.rawValue, "filter": filter.rawValue]
        if let folder { params["folder"] = folder }
        return try await call("mail.list", params, as: Rows.self).value.messages
    }

    /// A thread's messages held, oldest first; with `folder`, only those in it; with `opened`, only
    /// those to show with that message of it (those in Deleted and Junk only when it is there)
    /// (`mail.thread`). A daemon from before `opened` gives them all.
    public func thread(_ thread: String, folder: String? = nil, opened: String? = nil) async throws(ClientError)
        -> [MailRow] {
        var params = ["thread": thread]
        if let folder { params["folder"] = folder }
        if let opened, try await takes("opened", in: "mail.thread") { params["opened"] = opened }
        return try await call("mail.thread", params, as: Rows.self).value.messages
    }

    /// The rows of the messages named that are still held, in the order given (`mail.rows`).
    public func rows(_ ids: [String]) async throws(ClientError) -> [MailRow] {
        guard !ids.isEmpty else { return [] }
        return try await call("mail.rows", ["ids": ids.joined(separator: ",")], as: Rows.self).value.messages
    }

    /// Makes the change; each message's outcome, in the order given.
    @discardableResult
    public func change(_ change: MailChange) async throws(ClientError) -> [MailOutcome] {
        guard !change.ids.isEmpty else { return [] }
        let ids = change.ids.joined(separator: ",")
        let (command, params): (String, [String: String]) =
            switch change {
            case let .read(_, read): ("mail.mark", ["ids": ids, "read": read ? "yes" : "no"])
            case let .flagged(_, flagged): ("mail.mark", ["ids": ids, "flagged": flagged ? "yes" : "no"])
            case let .move(_, folder): ("mail.move", ["ids": ids, "folder": folder])
            case .archive: ("mail.archive", ["ids": ids])
            case .delete: ("mail.delete", ["ids": ids])
            case .report(_, .junk): ("mail.report", ["ids": ids])
            case .report(_, .phishing): ("mail.report", ["ids": ids, "phishing": "yes"])
            case .report(_, .notJunk): ("mail.report", ["ids": ids, "notJunk": "yes"])
            case .block: ("mail.block", ["ids": ids])
            }
        return try await call(command, params, as: Outcomes.self).value.results
    }

    /// Marks every unread message of the folder, or of every Inbox, read; how many it marked.
    @discardableResult
    public func markAllRead(folder: String?) async throws(ClientError) -> Int {
        try await call("mail.mark_all_read", folder.map { ["folder": $0] } ?? [:], as: Marked.self).value.marked
    }

    /// Brings older mail of the folder, or of every Inbox, from the servers; whether they hold more.
    /// A server that could not be asked, when none had more, is `server_failed`.
    public func fetchOlder(folder: String?) async throws(ClientError) -> Bool {
        try await call("mail.fetch_older", folder.map { ["folder": $0] } ?? [:], as: Older.self).value.more
    }

    /// Words of the mail held completing the last word of `text`, the ones in most messages first.
    public func suggest(_ text: String, limit: Int? = nil) async throws(ClientError) -> [String] {
        var params = ["text": text]
        if let limit { params["limit"] = String(limit) }
        return try await call("mail.suggest", params, as: Words.self).value.words
    }

    /// The unread mail of every Inbox, as the badge counts it (`mail.unread_count`).
    public func unreadCount() async throws(ClientError) -> Int {
        try await call("mail.unread_count", as: Unread.self).value.unread
    }
}
