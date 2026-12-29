// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// How a failure stands (the wire's `class`), whatever the protocol: it mends by itself and is
/// tried again (`passing`), it waits for the owner to sign in (`signIn`), it is refused for good
/// (`refused`), or it is the owner's to settle (`owner`); `none` is no failure.
public enum FailureClass: String, Sendable, Hashable {
    case none = ""
    case passing
    case signIn = "sign_in"
    case refused
    case owner

    /// The class the wire gives; from a daemon that gives none, what its `retryable` says (worth
    /// another try, else a failure refused for good). A class this client does not know is the
    /// owner's to settle: never taken as refused, nor as one that mends by itself.
    static func decoded(_ text: String?, retryable: Bool, code: String) -> FailureClass {
        guard let text else {
            if code.isEmpty { return .none }
            return retryable ? .passing : .refused
        }
        return FailureClass(rawValue: text) ?? .owner
    }
}

/// One entry of the journal (`diagnostics.journal`): a sync of an area of an account, a send or a
/// push, by its failure's code (`""` when it worked) and class. Nothing in it is text.
public struct JournalEntry: Sendable, Hashable, Decodable {
    /// When, as RFC 3339 text.
    public var time: String
    public var account: String
    /// `mail`, `calendar`, `contacts`, `send` or `push`.
    public var area: String
    public var code: String
    /// How the failure stands.
    public var failure: FailureClass
    /// The failure is worth another try without the owner doing anything.
    public var isRetryable: Bool { failure == .passing }

    public init(time: String, account: String, area: String, code: String, failure: FailureClass = .none) {
        self.time = time
        self.account = account
        self.area = area
        self.code = code
        self.failure = failure
    }

    /// The time; nil when it does not read.
    public var date: Date? { try? Date(time, strategy: .iso8601) }

    enum CodingKeys: String, CodingKey { case time, account, area, code, isRetryable = "retryable", failure = "class" }

    public init(from decoder: any Decoder) throws {
        let entry = try decoder.container(keyedBy: CodingKeys.self)
        time = try entry.decodeIfPresent(String.self, forKey: .time) ?? ""
        account = try entry.decodeIfPresent(String.self, forKey: .account) ?? ""
        area = try entry.decodeIfPresent(String.self, forKey: .area) ?? ""
        code = try entry.decodeIfPresent(String.self, forKey: .code) ?? ""
        failure = FailureClass.decoded(
            try entry.decodeIfPresent(String.self, forKey: .failure),
            retryable: try entry.decodeIfPresent(Bool.self, forKey: .isRetryable) ?? false, code: code)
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
