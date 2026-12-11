// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

private struct Searched: Decodable, Sendable {
    let messages: [MailRow]
    let broughtIn: [String]?
    let timedOut: [String]?
    let failed: [String]?

    enum CodingKeys: String, CodingKey {
        case messages
        case broughtIn = "brought_in"
        case timedOut = "timed_out"
        case failed
    }
}

/// The accounts a search on the servers asks, as it tells them before it asks any.
private struct SearchAsking: Decodable, Sendable {
    let accounts: [String]
}

/// What a search on the servers tells before its answer.
public enum SearchServerProgress: Sendable, Equatable {
    /// The accounts it asks, by id, told once before any is asked.
    case asking([String])
    /// One account done with it.
    case done(SearchAccountDone)
}

/// One account done with a search on the servers, as it is told before the answer: what it
/// brought in (none, for one that found nothing or failed).
public struct SearchAccountDone: Decodable, Sendable, Equatable {
    public let account: String
    public let broughtIn: [String]

    public init(account: String, broughtIn: [String] = []) {
        self.account = account
        self.broughtIn = broughtIn
    }

    enum CodingKeys: String, CodingKey {
        case account
        case broughtIn = "brought_in"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        account = try container.decode(String.self, forKey: .account)
        broughtIn = try container.decodeIfPresent([String].self, forKey: .broughtIn) ?? []
    }
}

private struct Files: Decodable, Sendable {
    let files: [MailFile]
}

private struct Forgotten: Decodable, Sendable {
    let forgotten: [String]
}

/// Whose mail a search for people asks: mail from them, or to or copied to them.
public enum MailSearchDirection: String, Sendable, Hashable {
    case from, to
}

/// A search asked without the search language (`mail.search` and `mail.files`' structured params):
/// each part given narrows it.
public struct MailSearchAsk: Sendable, Hashable {
    /// Words searched in the subject, the people and the text, as typed: never read as keys.
    public var text: String
    /// The mail of any of these addresses, in `direction` (either when nil).
    public var people: [String]
    public var direction: MailSearchDirection?
    /// Each, when set, keeps only the mail that is so (true) or is not (false).
    public var unread: Bool?
    public var flagged: Bool?
    public var attachment: Bool?
    /// Only mail from before this day.
    public var before: Date?

    public init(
        text: String = "", people: [String] = [], direction: MailSearchDirection? = nil, unread: Bool? = nil,
        flagged: Bool? = nil, attachment: Bool? = nil, before: Date? = nil
    ) {
        self.text = text
        self.people = people
        self.direction = direction
        self.unread = unread
        self.flagged = flagged
        self.attachment = attachment
        self.before = before
    }

    var params: [String: String] {
        var params: [String: String] = [:]
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { params["text"] = words }
        if !people.isEmpty { params["people"] = people.joined(separator: ",") }
        if let direction { params["direction"] = direction.rawValue }
        for (name, value) in [("unread", unread), ("flagged", flagged), ("attachment", attachment)] {
            if let value { params[name] = value ? "yes" : "no" }
        }
        if let before { params["before"] = before.formatted(.iso8601.year().month().day()) }
        return params
    }

    /// The search in the search language, for a daemon from before the structured params: one
    /// query per address and direction, the language having no "or" (one query without people).
    /// Each word is searched as a word: one that would read as a key, or as "not", is quoted. Unread
    /// no is `is:read`; the language has no "not flagged" or "without attachments", so such a
    /// search is refused rather than asked without them.
    func queries() throws(ClientError) -> [String] {
        var terms: [String] = text.split(whereSeparator: \.isWhitespace).prefix(32).map { word in
            let clean = word.replacingOccurrences(of: "\"", with: "")
            return clean.contains(":") || clean.hasPrefix("-") ? Self.quoted(clean) : clean
        }.filter { !$0.isEmpty }
        if let unread { terms.append(unread ? "is:unread" : "is:read") }
        if flagged == true { terms.append("is:flagged") }
        if attachment == true { terms.append("has:attachment") }
        if flagged == false || attachment == false {
            throw .engine(code: "resolve_failed", message: "the search language has no \"not\"", payload: nil)
        }
        if let before { terms.append("before:" + before.formatted(.iso8601.year().month().day())) }
        let rest = terms.joined(separator: " ")
        guard !people.isEmpty else { return [rest] }
        let keys = direction.map { ["\($0.rawValue):"] } ?? ["from:", "to:"]
        return people.flatMap { address in
            keys.map { key in [key + Self.quoted(address), rest].filter { !$0.isEmpty }.joined(separator: " ") }
        }
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\"", with: "") + "\""
    }
}

extension EngineClient {
    /// A page of what `ask` finds, newest first (`mail.search`); with `server`, the servers are
    /// asked first for mail not held, and `progress` hears, before the page, the accounts asked and
    /// then each account as it is done, with what it brought in.
    public func search(
        _ ask: MailSearchAsk, limit: Int? = nil, server: Bool = false, cursor: String? = nil,
        progress: (@Sendable (SearchServerProgress) -> Void)? = nil
    ) async throws(ClientError) -> MailPage {
        // A next page is asked with its cursor alone, which carries the search.
        guard cursor == nil else { return try await searchPage([:], cursor: cursor, progress: progress) }
        var params = ask.params
        if !(try await takes("text", in: "mail.search")) {
            // A daemon from before the structured params is asked in the search language.
            let queries = try ask.queries()
            guard queries.count == 1, let query = queries.first else {
                return try await searchEach(queries, limit: limit, server: server, progress: progress)
            }
            params = ["query": query]
        }
        if let limit { params["limit"] = String(limit) }
        if server { params["server"] = "yes" }
        return try await searchPage(params, cursor: nil, progress: progress)
    }

    private func searchPage(
        _ params: [String: String], cursor: String?, progress: (@Sendable (SearchServerProgress) -> Void)?
    ) async throws(ClientError) -> MailPage {
        var told: (@Sendable (EngineEvent) -> Void)?
        if let progress {
            told = { event in
                if let news = Self.searchProgress(event) { progress(news) }
            }
        }
        let page = try await call("mail.search", params, cursor: cursor, as: Searched.self, progress: told)
        return MailPage(
            rows: page.value.messages, next: page.next, broughtIn: page.value.broughtIn ?? [],
            timedOut: page.value.timedOut ?? [], failed: page.value.failed ?? [])
    }

    /// A daemon from before the structured params, asked a search the language needs more than one
    /// query for: each asked, what they find put together newest first, each message once, up to
    /// `limit`, with no next page.
    private func searchEach(
        _ queries: [String], limit: Int?, server: Bool, progress: (@Sendable (SearchServerProgress) -> Void)?
    ) async throws(ClientError) -> MailPage {
        var rows: [MailRow] = []
        var seen = Set<String>()
        var merged = MailPage(rows: [])
        for query in queries {
            var params = ["query": query]
            if let limit { params["limit"] = String(limit) }
            if server { params["server"] = "yes" }
            let page = try await searchPage(params, cursor: nil, progress: progress)
            rows += page.rows.filter { seen.insert($0.id).inserted }
            merged.broughtIn += page.broughtIn
            merged.timedOut += page.timedOut.filter { !merged.timedOut.contains($0) }
            merged.failed += page.failed.filter { !merged.failed.contains($0) }
        }
        rows.sort { ($0.date, $0.id) > ($1.date, $1.id) }
        merged.rows = limit.map { Array(rows.prefix($0)) } ?? rows
        return merged
    }

    /// The files of the mail `ask` finds whose bodies are held (`mail.files`), newest first. A
    /// daemon from before the structured params is asked in the search language, once per query
    /// it takes (`MailSearchAsk.queries()`), each file once.
    public func files(_ ask: MailSearchAsk, limit: Int? = nil) async throws(ClientError) -> [MailFile] {
        guard try await takes("text", in: "mail.files") else {
            var found: [MailFile] = []
            var seen = Set<String>()
            for query in try ask.queries() {
                var params = ["query": query]
                if let limit { params["limit"] = String(limit) }
                found += try await call("mail.files", params, as: Files.self).value.files.filter {
                    seen.insert("\($0.message.id)#\($0.index)").inserted
                }
            }
            let newestFirst = found.sorted {
                ($0.message.date, $0.message.id, -$0.index) > ($1.message.date, $1.message.id, -$1.index)
            }
            return limit.map { Array(newestFirst.prefix($0)) } ?? newestFirst
        }
        var params = ask.params
        if let limit { params["limit"] = String(limit) }
        return try await call("mail.files", params, as: Files.self).value.files
    }

    /// What a search's progress tells: the accounts asked, or one account done; nil for a note alone.
    static func searchProgress(_ event: EngineEvent) -> SearchServerProgress? {
        guard event.type == "progress", let payload = event.payload else { return nil }
        if let done = payload.decode(SearchAccountDone.self) { return .done(done) }
        if let asking = payload.decode(SearchAsking.self) { return .asking(asking.accounts) }
        return nil
    }

    /// Lets go of what a search on the servers brought in, once the search is done with
    /// (`mail.forget_found`); a message with a change waiting stays. The messages that went.
    @discardableResult
    public func forgetFound(_ ids: [String]) async throws(ClientError) -> [String] {
        guard !ids.isEmpty else { return [] }
        return try await call("mail.forget_found", ["ids": ids.joined(separator: ",")], as: Forgotten.self)
            .value.forgotten
    }
}
