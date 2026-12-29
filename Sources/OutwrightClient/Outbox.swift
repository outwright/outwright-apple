// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A change waiting for the server (`mail.pending`).
public struct PendingChange: Sendable, Equatable, Decodable {
    public var id: String
    public var account: String
    /// The change, as the engine names it (`send`, `save_draft`, `move`, …).
    public var kind: String
    public var message: String?
    public var attempts: Int
    public var code: String?

    public init(
        id: String, account: String, kind: String, message: String? = nil, attempts: Int = 0, code: String? = nil
    ) {
        self.id = id
        self.account = account
        self.kind = kind
        self.message = message
        self.attempts = attempts
        self.code = code
    }

    /// A message queued to be sent.
    public var isSend: Bool { kind == "send" }
}

private struct Pending: Decodable, Sendable {
    let pending: [PendingChange]
}

private struct Nothing: Decodable, Sendable {}

private struct Released: Decodable, Sendable {
    let released: Int
}

/// The outbox: the changes waiting for the server, and the sends an app holds for Undo.
extension EngineClient {
    /// The changes waiting for the server, of one account or of all (`mail.pending`).
    public func pending(account: String? = nil) async throws(ClientError) -> [PendingChange] {
        try await call("mail.pending", account.map { ["account": $0] } ?? [:], as: Pending.self).value.pending
    }

    /// Takes a queued send back (`mail.pending_discard`): its draft stays in Drafts, not sent.
    public func discardPending(_ id: String) async throws(ClientError) {
        _ = try await call("mail.pending_discard", ["id": id], as: Nothing.self)
    }

    /// Lets the held sends of one account, or of all, go now (`mail.pending_release`): how many.
    @discardableResult
    public func releaseHeld(account: String? = nil) async throws(ClientError) -> Int {
        try await call("mail.pending_release", account.map { ["account": $0] } ?? [:], as: Released.self).value.released
    }
}
