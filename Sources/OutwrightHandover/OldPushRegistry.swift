// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A relay subscription as the Swift engine wrote it: its id and the URL the mail server pushes to.
struct OldRelaySubscription: Decodable {
    var id: String
    var pushURL: URL
}

/// The account a registration names, of all the Swift model's account: its id.
struct OldAccountReference: Decodable {
    struct RawID: Decodable { var raw: UUID }
    var id: RawID
}

/// A registration as the Swift engine wrote it; one from before push methods named its handle
/// `jmapID`, and those were all JMAP.
struct OldPushRegistration: Decodable {
    var account: OldAccountReference
    var relay: OldRelaySubscription
    var method: String?
    var handle: String?
    var jmapID: String?
    var address: URL?
}

/// An address issued and not yet checked (`issued.<account id>`).
struct OldIssuedAddress: Decodable {
    struct Address: Decodable {
        var handle: String
        var url: URL
    }

    var relay: OldRelaySubscription
    var method: String
    var address: Address
}

/// The relay device (`device`): its id and secret, and the APNs token it was last given.
struct OldPushDevice: Decodable {
    struct Relay: Decodable {
        var deviceID: String
        var secret: String
    }

    var device: Relay
    var token: Data
}

/// A registration, or an address issued, as `push.import_registry` takes it.
struct HandedEntry: Encodable {
    var account: String
    var subscription: String
    var pushURL: String
    var method: String
    var handle: String
    var address: String
    /// A registration's method secret; an issued address has none.
    var keys: Data?

    enum CodingKeys: String, CodingKey {
        case account, subscription, method, handle, address, keys
        case pushURL = "push_url"
    }
}

/// `push.import_registry`'s JSON (protocol.md, Push).
struct HandedRegistry: Encodable {
    struct Device: Encodable {
        var id: String
        var secret: String
        var token: Data
    }

    var device: Device?
    var registrations: [HandedEntry]
    var issued: [HandedEntry]
    var dropped: [String]
}

/// The Swift engine's push registry: the accounts with push on, as JSON in the app group
/// (`push-registry.json`, a subscription id to its registration), their secrets and the device in
/// the push service's keychain items. Read as the Swift `PushRegistry` read it: a file that does
/// not read, or is over 1 MiB, holds nothing.
struct OldPushRegistry {
    let file: URL?
    let keychain: any OldKeychain

    static let maxFileSize = 1 << 20

    func registrations() -> [String: OldPushRegistration] {
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else { return [:] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maxFileSize + 1), data.count <= Self.maxFileSize else {
            return [:]
        }
        return (try? JSONDecoder().decode([String: OldPushRegistration].self, from: data)) ?? [:]
    }

    /// The accounts with push on (by the Swift model's id), whose Notifications switch was on.
    func accountsWithPush() throws(HandoverError) -> Set<String> {
        Set(registrations().values.map(\.account.id.raw.uuidString))
    }

    private func item(_ name: String) throws(HandoverError) -> Data? {
        try keychain.item(service: OldKeychainServices.push, account: name)
    }

    /// The registry as `push.import_registry` takes it, for the accounts carried; nil when there
    /// is nothing in it.
    func handed(accounts: [String]) throws(HandoverError) -> Data? {
        var handed = HandedRegistry(registrations: [], issued: [], dropped: [])
        if let data = try item("device"), let device = try? JSONDecoder().decode(OldPushDevice.self, from: data) {
            handed.device = HandedRegistry.Device(
                id: device.device.deviceID, secret: device.device.secret, token: device.token)
        }
        for (id, registration) in registrations().sorted(by: { $0.key < $1.key }) {
            guard let handle = registration.handle ?? registration.jmapID else { continue }
            handed.registrations.append(HandedEntry(
                account: registration.account.id.raw.uuidString, subscription: id,
                pushURL: registration.relay.pushURL.absoluteString, method: registration.method ?? "jmap",
                handle: handle, address: registration.address?.absoluteString ?? "", keys: try item("keys." + id)))
        }
        for account in accounts {
            if let data = try item("issued." + account),
                let issued = try? JSONDecoder().decode(OldIssuedAddress.self, from: data) {
                handed.issued.append(HandedEntry(
                    account: account, subscription: issued.relay.id, pushURL: issued.relay.pushURL.absoluteString,
                    method: issued.method, handle: issued.address.handle, address: issued.address.url.absoluteString))
            }
            if try item("dropped." + account) != nil {
                handed.dropped.append(account)
            }
        }
        let empty = handed.device == nil && handed.registrations.isEmpty && handed.issued.isEmpty
            && handed.dropped.isEmpty
        return empty ? nil : try OldJSON.encode(handed)
    }
}
