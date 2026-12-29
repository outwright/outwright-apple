// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// A sender blocked on an account: their mail goes to Junk (`mail.block`).
public struct BlockedSender: Sendable, Equatable, Identifiable, Decodable {
    public var account: String
    /// The address, lowercased, as the engine keeps it.
    public var address: String
    public var blockedAt: Date
    public var id: String { account + "/" + address }

    public init(account: String, address: String, blockedAt: Date) {
        self.account = account
        self.address = address
        self.blockedAt = blockedAt
    }

    enum CodingKeys: String, CodingKey {
        case account, address, blockedAt
    }

    public init(from decoder: any Decoder) throws {
        let entry = try decoder.container(keyedBy: CodingKeys.self)
        account = try entry.decode(String.self, forKey: .account)
        address = try entry.decode(String.self, forKey: .address)
        blockedAt = EngineDate.parse(try entry.decodeIfPresent(String.self, forKey: .blockedAt) ?? "") ?? .distantPast
    }
}

private struct BlockedSendersAnswer: Decodable, Sendable {
    let senders: [BlockedSender]
}

private struct Nothing: Decodable, Sendable {}

extension EngineClient {
    /// Every account's blocked senders (`mail.blocked`).
    public func blockedSenders() async throws(ClientError) -> [BlockedSender] {
        try await call("mail.blocked", [:], as: BlockedSendersAnswer.self).value.senders
    }

    /// Takes the address off the account's blocked senders (`mail.unblock`).
    public func unblock(account: String, address: String) async throws(ClientError) {
        _ = try await call("mail.unblock", ["account": account, "address": address], as: Nothing.self)
    }
}
