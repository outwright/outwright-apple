// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// One of an account's extra sender addresses (`accounts.addresses`): the name it sends under and,
/// when `ownSignature`, a signature of its own; else it signs with the account's.
public struct EngineSenderAddress: Sendable, Equatable, Identifiable, Decodable {
    public var address: String
    public var name: String
    public var signature: String
    public var ownSignature: Bool

    public var id: String { address.lowercased() }

    public init(address: String, name: String = "", signature: String = "", ownSignature: Bool = false) {
        self.address = address
        self.name = name
        self.signature = signature
        self.ownSignature = ownSignature
    }

    enum CodingKeys: String, CodingKey { case address, name, signature, ownSignature }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        address = try row.decode(String.self, forKey: .address)
        name = try row.decodeIfPresent(String.self, forKey: .name) ?? ""
        signature = try row.decodeIfPresent(String.self, forKey: .signature) ?? ""
        ownSignature = try row.decodeIfPresent(Bool.self, forKey: .ownSignature) ?? false
    }
}

/// The addresses an account's server says it has (`accounts.addresses.suggest`), and whether that
/// list is the server's own word on who may send: one added from it then needs no check.
public struct SuggestedAddresses: Sendable, Equatable {
    public var addresses: [EngineSenderAddress]
    public var fromServer: Bool

    public init(addresses: [EngineSenderAddress], fromServer: Bool) {
        self.addresses = addresses
        self.fromServer = fromServer
    }
}

/// The server's answer refusing an address as a sender (the payload of a `refused` add).
public struct SenderRefusal: Sendable, Equatable, Decodable {
    public var code: Int
    public var text: String
}

private struct Addresses: Decodable, Sendable {
    let addresses: [EngineSenderAddress]
}

private struct Suggested: Decodable, Sendable {
    let addresses: [EngineSenderAddress]
    let fromServer: Bool?
}

extension EngineClient {
    /// The extra addresses the account sends from (`accounts.addresses`).
    public func senderAddresses(_ account: String) async throws(ClientError) -> [EngineSenderAddress] {
        try await call("accounts.addresses", ["id": account], as: Addresses.self).value.addresses
    }

    /// The addresses the account's server knows that it does not send from yet; empty where the
    /// server cannot say (`accounts.addresses.suggest`).
    public func suggestedAddresses(_ account: String) async throws(ClientError) -> SuggestedAddresses {
        let found = try await call("accounts.addresses.suggest", ["id": account], as: Suggested.self).value
        return SuggestedAddresses(addresses: found.addresses, fromServer: found.fromServer ?? false)
    }

    /// Lets the account send from another address, once its mail server says it may
    /// (`accounts.addresses.add`): a refusal is `refused`, its payload a `SenderRefusal`; a server
    /// that could not be asked `server_failed`. `fromServer`: it was picked from the server's list.
    @discardableResult
    public func addSenderAddress(_ account: String, address: String, name: String, fromServer: Bool = false)
        async throws(ClientError) -> [EngineSenderAddress] {
        var params = ["id": account, "address": address, "name": name]
        if fromServer { params["from_server"] = "yes" }
        return try await call("accounts.addresses.add", params, as: Addresses.self).value.addresses
    }

    /// Keeps the address's name and signature (`accounts.addresses.update`).
    @discardableResult
    public func updateSenderAddress(_ account: String, _ sender: EngineSenderAddress) async throws(ClientError)
        -> [EngineSenderAddress] {
        let params = ["id": account, "address": sender.address, "name": sender.name, "signature": sender.signature,
                      "own_signature": sender.ownSignature ? "yes" : "no"]
        return try await call("accounts.addresses.update", params, as: Addresses.self).value.addresses
    }

    /// Stops the account sending from the address (`accounts.addresses.remove`).
    @discardableResult
    public func removeSenderAddress(_ account: String, address: String) async throws(ClientError)
        -> [EngineSenderAddress] {
        try await call("accounts.addresses.remove", ["id": account, "address": address], as: Addresses.self)
            .value.addresses
    }
}
