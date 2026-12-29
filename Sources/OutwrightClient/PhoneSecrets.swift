// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import Security

/// Generic password items of the keychain, by service and account, as the platform's services
/// keep them: readable after the first unlock (the extension runs while the phone is locked), never
/// synced or backed up off this device. Each call answers the keychain's status.
public protocol KeychainItems: Sendable {
    func read(service: String, account: String) -> (status: Int32, data: Data?)
    func update(service: String, account: String, value: Data) -> Int32
    func add(service: String, account: String, value: Data) -> Int32
    func delete(service: String, account: String) -> Int32
    /// The accounts of every item of the service.
    func accounts(service: String) -> (status: Int32, accounts: [String])
}

/// The data protection keychain. The app's keychain group is shared with the extension by their
/// entitlements. Its items stay on this device.
public struct SystemKeychain: KeychainItems {
    public init() {}

    /// What an add writes: the item's query and its values.
    func attributes(service: String, account: String, value: Data) -> [String: Any] {
        query(service, account).merging(values(value)) { _, new in new }
    }

    private func query(_ service: String, _ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true
        ]
    }

    private func values(_ value: Data) -> [String: Any] {
        [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
    }

    public func read(service: String, account: String) -> (status: Int32, data: Data?) {
        var search = query(service, account)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        return (status, result as? Data)
    }

    public func update(service: String, account: String, value: Data) -> Int32 {
        SecItemUpdate(query(service, account) as CFDictionary, values(value) as CFDictionary)
    }

    public func add(service: String, account: String, value: Data) -> Int32 {
        SecItemAdd(attributes(service: service, account: account, value: value) as CFDictionary, nil)
    }

    public func delete(service: String, account: String) -> Int32 {
        SecItemDelete(query(service, account) as CFDictionary)
    }

    public func accounts(service: String) -> (status: Int32, accounts: [String]) {
        var search = query(service, "")
        search.removeValue(forKey: kSecAttrAccount as String)
        search[kSecReturnAttributes as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        let items = result as? [[String: Any]] ?? []
        return (status, items.compactMap { $0[kSecAttrAccount as String] as? String })
    }
}

/// The engine's secrets as keychain items of their own service.
public final class PhoneSecrets: Sendable {
    public static let service = "app.outwright.engine"

    private let items: any KeychainItems
    private let service: String

    public convenience init(items: any KeychainItems = SystemKeychain()) {
        self.init(items: items, service: Self.service)
    }

    init(items: any KeychainItems, service: String) {
        self.items = items
        self.service = service
    }

    /// The secret under `key`; empty when there is none, an error when the keychain is locked.
    public func get(_ key: String?) throws(PlatformError) -> Data {
        guard let key else { throw PlatformError(text: "no key") }
        let (status, data) = items.read(service: service, account: key)
        switch PlatformCodes.secretsRead(status: status, data: data) {
        case let .found(data): return data
        case .missing: return Data()
        case .locked: throw PlatformError(text: PlatformCodes.locked)
        case let .failed(status): throw PlatformError(text: "the keychain answered \(status)")
        }
    }

    public func set(_ key: String?, value: Data?) throws(PlatformError) {
        guard let key, let value else { throw PlatformError(text: "no key") }
        let status = items.update(service: service, account: key, value: value)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw PlatformError(text: "the keychain answered \(status)") }
        let added = items.add(service: service, account: key, value: value)
        guard added == errSecSuccess else { throw PlatformError(text: "the keychain answered \(added)") }
    }

    /// Keeps `value` under `key` only when there is none: `PlatformCodes.exists` when there is.
    public func add(_ key: String?, value: Data?) throws(PlatformError) {
        guard let key, let value else { throw PlatformError(text: "no key") }
        let status = items.add(service: service, account: key, value: value)
        if status == errSecSuccess { return }
        guard status != errSecDuplicateItem else { throw PlatformError(text: PlatformCodes.exists) }
        throw PlatformError(text: "the keychain answered \(status)")
    }

    /// Every key kept under the service; an error when the keychain is locked.
    public func keys() throws(PlatformError) -> [String] {
        let (status, accounts) = items.accounts(service: service)
        switch status {
        case errSecSuccess: return accounts
        case errSecItemNotFound: return []
        case errSecInteractionNotAllowed: throw PlatformError(text: PlatformCodes.locked)
        default: throw PlatformError(text: "the keychain answered \(status)")
        }
    }

    public func remove(_ key: String?) throws(PlatformError) {
        guard let key else { return }
        let status = items.delete(service: service, account: key)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw PlatformError(text: "the keychain answered \(status)")
        }
    }
}
