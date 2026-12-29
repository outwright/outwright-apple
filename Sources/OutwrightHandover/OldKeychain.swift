// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import Security

/// The keychain services the Swift engine kept its secrets under, as the handover and its parts
/// ask for them (the build names the keychain's own, `OldKeychainNames`): account passwords and refresh
/// tokens (`<account id>`, `<account id>.microsoft-refresh`), subscribed calendars' addresses
/// (`subscription.<key>`), what a setup remembered (`setup-memory`), OpenPGP's secret keys
/// (`openpgp.<fingerprint>`) and S/MIME's (`smime.<fingerprint>`) under the one; the push device,
/// keys, issued addresses and dropped flags (`device`, `keys.<subscription>`, `issued.<account id>`,
/// `dropped.<account id>`) and the App Attest key id under the other.
public enum OldKeychainServices {
    public static let engine = "engine"
    public static let push = "push"
    /// The App Attest key id an earlier build kept: nothing reads it now, and the handover leaves it.
    public static let attestKey = "appAttestKeyID"
    /// The names the closed modules' items begin with under `engine`: OpenPGP's secret keys and
    /// S/MIME's private keys. A part's items go only when its part was handed over.
    public static let partPrefixes = ["openpgp.", "smime."]
}

/// The keychain services the Swift engine kept its secrets under in this build, by the build's own
/// settings (`OutwrightOldKeychainService`, `OutwrightOldPushKeychainService`); nil for one the build
/// names none for, and the handover then reads and removes nothing of it.
public struct OldKeychainNames: Sendable, Equatable {
    public var engine: String?
    public var push: String?

    public init(engine: String?, push: String?) {
        self.engine = engine
        self.push = push
    }

    /// A build with no old app to hand over from: the open build.
    public static let none = OldKeychainNames(engine: nil, push: nil)
}

/// A keychain read under the build's names for the old services: a service the build names none
/// for has no items, and removing them removes nothing.
struct NamedOldKeychain: OldKeychain {
    let base: any OldKeychain
    let names: OldKeychainNames

    func service(_ asked: String) -> String? {
        switch asked {
        case OldKeychainServices.engine: names.engine
        case OldKeychainServices.push: names.push
        default: nil
        }
    }

    func item(service asked: String, account: String) throws(HandoverError) -> Data? {
        guard let service = service(asked) else { return nil }
        return try base.item(service: service, account: account)
    }

    func removeAll(service asked: String, except: Set<String>, keepingPrefixes: [String]) throws(HandoverError) {
        guard let service = service(asked) else { return }
        try base.removeAll(service: service, except: except, keepingPrefixes: keepingPrefixes)
    }
}

/// The keychain as the handover reads it: an item of a service, and every item of a service gone.
public protocol OldKeychain: Sendable {
    /// The item's data; nil when there is none. `.locked` before the phone's first unlock.
    func item(service: String, account: String) throws(HandoverError) -> Data?
    /// Removes every item of the service but those named in `except` and those whose name begins
    /// with one of `keepingPrefixes`.
    func removeAll(service: String, except: Set<String>, keepingPrefixes: [String]) throws(HandoverError)
}

extension OldKeychain {
    /// The item as UTF-8 text; nil when there is none or it is not text.
    func text(service: String, account: String) throws(HandoverError) -> String? {
        try item(service: service, account: account).flatMap { String(data: $0, encoding: .utf8) }
    }
}

/// The system keychain.
public struct SystemKeychain: OldKeychain {
    public init() {}

    private func query(_ service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true
        ]
    }

    public func item(service: String, account: String) throws(HandoverError) -> Data? {
        var search = query(service)
        search[kSecAttrAccount as String] = account
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw .unreadable }
            return data
        case errSecItemNotFound:
            return nil
        case errSecInteractionNotAllowed:
            throw .locked
        default:
            throw .unreadable
        }
    }

    public func removeAll(service: String, except: Set<String>, keepingPrefixes: [String]) throws(HandoverError) {
        var search = query(service)
        search[kSecReturnAttributes as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            throw status == errSecInteractionNotAllowed ? .locked : .notRemoved
        }
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String, !except.contains(account),
                !keepingPrefixes.contains(where: account.hasPrefix)
            else { continue }
            var one = query(service)
            one[kSecAttrAccount as String] = account
            let removed = SecItemDelete(one as CFDictionary)
            guard removed == errSecSuccess || removed == errSecItemNotFound else { throw .notRemoved }
        }
    }
}
