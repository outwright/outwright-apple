// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
public import OutwrightClient

extension EngineAccount {
    /// Every address the account is the owner as, lowercased: its own and its extra ones.
    var ownAddresses: Set<String> {
        Set([address.lowercased()] + senders.map { $0.address.lowercased() }).subtracting([""])
    }

    /// The account as one of its extra addresses, as the modules' screens take it: addressed by the
    /// account's id and the address ("<id>/<address>"), so its keys, certificates and settings are
    /// the address's own.
    public func seen(as address: String, name: String = "") -> EngineAccount {
        EngineAccount(
            id: id + "/" + address.lowercased(), name: self.name, senderName: name.isEmpty ? senderName : name,
            initials: initials, address: address, provider: provider, color: color, sync: sync)
    }
}

/// Why an address was not added or changed, as the Addresses screen says it.
enum SenderAddressFailure: Sendable, Equatable {
    /// The mail server does not let the account send from it: its answer.
    case refused(String)
    /// The mail server could not be asked; trying again may do.
    case unchecked
    /// Not an address, or one the account has.
    case invalid
    /// Anything else: nothing changed.
    case notSaved
}

/// An account's extra sender addresses on its settings: those it has, those its server offers,
/// and adding, changing and removing one through the engine.
@Observable @MainActor
final class SenderAddressesModel {
    let account: String
    @ObservationIgnored private let client: EngineClient
    /// Told after each change the engine kept, so what else shows the account's addresses (the
    /// app's accounts, compose's From menu) is read again.
    @ObservationIgnored private let changed: @MainActor () async -> Void
    private(set) var addresses: [EngineSenderAddress] = []
    /// The server's addresses the account does not send from yet.
    private(set) var suggested: [EngineSenderAddress] = []
    /// The server's list is its own word on who may send: one picked from it is not checked.
    private(set) var suggestedFromServer = false
    var failure: SenderAddressFailure?
    /// The account's addresses could not be read: none shown is not none held.
    private(set) var readFailed = false
    private(set) var isWorking = false

    init(account: String, client: EngineClient, changed: @escaping @MainActor () async -> Void = {}) {
        self.account = account
        self.client = client
        self.changed = changed
    }

    /// Adding starts over: what the last try was answered is not shown again.
    func startAdding() { failure = nil }

    func load() async {
        let list = try? await client.senderAddresses(account)
        readFailed = list == nil
        if let list { addresses = list }
        if let found = try? await client.suggestedAddresses(account) {
            suggestedFromServer = found.fromServer
            setSuggested(found.addresses)
        }
    }

    /// Adds the address once the server says the account may send from it; false when it did not.
    func add(address: String, name: String, fromServer: Bool) async -> Bool {
        await working { () throws(ClientError) in
            addresses = try await client.addSenderAddress(account, address: address, name: name, fromServer: fromServer)
            setSuggested(suggested)
        }
    }

    /// Keeps the address's name and signature; false when it was not kept.
    func update(_ sender: EngineSenderAddress) async -> Bool {
        await working { () throws(ClientError) in addresses = try await client.updateSenderAddress(account, sender) }
    }

    /// Removes the address; false when it was not removed.
    @discardableResult
    func remove(_ address: String) async -> Bool {
        await working { () throws(ClientError) in
            addresses = try await client.removeSenderAddress(account, address: address)
        }
    }

    private func setSuggested(_ list: [EngineSenderAddress]) {
        let have = Set(addresses.map(\.id))
        suggested = list.filter { !have.contains($0.id) }
    }

    private func working(_ body: () async throws(ClientError) -> Void) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        failure = nil
        do throws(ClientError) {
            try await body()
            await changed()
            return true
        } catch {
            failure = Self.failure(error)
            return false
        }
    }

    static func failure(_ error: ClientError) -> SenderAddressFailure {
        guard case let .engine(code, _, payload) = error else { return .notSaved }
        switch code {
        case "refused":
            guard let refusal = payload?.decode(SenderRefusal.self) else { return .refused("") }
            return .refused("\(refusal.code) \(refusal.text)")
        case "server_failed": return .unchecked
        case "invalid_input": return .invalid
        default: return .notSaved
        }
    }
}
