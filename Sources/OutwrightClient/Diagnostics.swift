// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// One entry of the journal (`diagnostics.journal`): a sync of an area of an account, a send or a
/// push, by its failure's code (`""` when it worked). Nothing in it is text.
public struct JournalEntry: Sendable, Hashable, Decodable {
    /// When, as RFC 3339 text.
    public var time: String
    public var account: String
    /// `mail`, `calendar`, `contacts`, `send` or `push`.
    public var area: String
    public var code: String
    /// The failure is worth another try without the owner doing anything.
    public var isRetryable: Bool

    public init(time: String, account: String, area: String, code: String, isRetryable: Bool) {
        self.time = time
        self.account = account
        self.area = area
        self.code = code
        self.isRetryable = isRetryable
    }

    /// The time; nil when it does not read.
    public var date: Date? { try? Date(time, strategy: .iso8601) }

    enum CodingKeys: String, CodingKey { case time, account, area, code, isRetryable = "retryable" }

    public init(from decoder: any Decoder) throws {
        let entry = try decoder.container(keyedBy: CodingKeys.self)
        time = try entry.decodeIfPresent(String.self, forKey: .time) ?? ""
        account = try entry.decodeIfPresent(String.self, forKey: .account) ?? ""
        area = try entry.decodeIfPresent(String.self, forKey: .area) ?? ""
        code = try entry.decodeIfPresent(String.self, forKey: .code) ?? ""
        isRetryable = try entry.decodeIfPresent(Bool.self, forKey: .isRetryable) ?? false
    }
}

/// A page of the journal, newest first, with the cursor of the next while more remains.
public struct JournalPage: Sendable, Hashable {
    public var entries: [JournalEntry]
    public var next: String?

    public init(entries: [JournalEntry], next: String?) {
        self.entries = entries
        self.next = next
    }
}

private struct Journal: Decodable, Sendable {
    let entries: [JournalEntry]
}

private struct Export: Decodable, Sendable {
    let archive: String
}

extension EngineClient {
    /// The diagnostics report the engine makes for Send diagnostics (`diagnostics.export`), decoded.
    public func diagnosticsArchive() async throws(ClientError) -> Data {
        let text = try await call("diagnostics.export", as: Export.self).value.archive
        guard let data = Data(base64Encoded: text) else { throw .malformed }
        return data
    }

    /// A page of the journal, newest first (`diagnostics.journal`): the first with `limit` entries,
    /// a further one by its `cursor`.
    public func journal(limit: Int = 100, cursor: String? = nil) async throws(ClientError) -> JournalPage {
        let params = cursor == nil ? ["limit": String(min(max(limit, 1), 1000))] : [:]
        let page = try await call("diagnostics.journal", params, cursor: cursor, as: Journal.self)
        return JournalPage(entries: page.value.entries, next: page.next)
    }
}
