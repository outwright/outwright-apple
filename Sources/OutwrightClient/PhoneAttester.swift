// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import CryptoKit
import DeviceCheck
import Security
public import Foundation

/// App Attest (DeviceCheck's), as the attester has it.
public protocol AttestService: Sendable {
    var isSupported: Bool { get }
    func generateKey() async throws(PlatformError) -> String
    func attestKey(_ keyID: String, clientDataHash: Data) async throws(PlatformError) -> Data
    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws(PlatformError) -> Data
}

/// DeviceCheck's App Attest service.
public struct SystemAttestService: AttestService {
    public init() {}

    public var isSupported: Bool { DCAppAttestService.shared.isSupported }

    public func generateKey() async throws(PlatformError) -> String {
        do {
            return try await DCAppAttestService.shared.generateKey()
        } catch {
            throw PlatformError(text: "no App Attest key")
        }
    }

    public func attestKey(_ keyID: String, clientDataHash: Data) async throws(PlatformError) -> Data {
        do {
            return try await DCAppAttestService.shared.attestKey(keyID, clientDataHash: clientDataHash)
        } catch {
            throw PlatformError(text: "the attestation failed")
        }
    }

    public func generateAssertion(_ keyID: String, clientDataHash: Data) async throws(PlatformError) -> Data {
        do {
            return try await DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: clientDataHash)
        } catch {
            throw PlatformError(text: "the assertion failed")
        }
    }
}

/// App Attest for the push relay. The key id is kept under the build's service, which the full
/// build sets to where the Swift engine kept it, so a device the relay registered before the switch
/// keeps its key; a locked keychain, which may hold that key, never has it replaced by a new one.
public final class PhoneAttester: Sendable {
    public static let slot = "appAttestKeyID"
    /// How long the engine waits for App Attest.
    static let patience = Duration.seconds(30)

    private let items: any KeychainItems
    private let service: String
    private let attest: any AttestService

    public init(
        items: any KeychainItems = SystemKeychain(), service: String, attest: any AttestService = SystemAttestService()
    ) {
        self.items = items
        self.service = service
        self.attest = attest
    }

    /// The key the relay knows this device by: the one kept, else a new one, kept from now on.
    public func keyID() throws(PlatformError) -> String {
        let (status, data) = items.read(service: service, account: Self.slot)
        switch PlatformCodes.attestKey(PlatformCodes.secretsRead(status: status, data: data)) {
        case .use(let id):
            return id
        case .refuse:
            throw PlatformError(text: "the keychain answered \(status)")
        case .make:
            break
        }
        guard attest.isSupported else { throw PlatformError(text: "App Attest is not supported here") }
        let attest = attest
        let id = try waited(within: Self.patience) { () throws(PlatformError) in try await attest.generateKey() }.get()
        _ = items.delete(service: service, account: Self.slot)
        let added = items.add(service: service, account: Self.slot, value: Data(id.utf8))
        // A key not kept would be made again next time, and the relay would not know it.
        guard added == errSecSuccess else { throw PlatformError(text: "the keychain answered \(added)") }
        return id
    }

    public func attest(_ keyID: String?, challenge: String?) throws(PlatformError) -> Data {
        guard let keyID, let challenge else { throw PlatformError(text: "the attestation failed") }
        let attest = attest
        let hash = Self.hash(challenge)
        return try waited(within: Self.patience) { () throws(PlatformError) in
            try await attest.attestKey(keyID, clientDataHash: hash)
        }.get()
    }

    public func assert(_ keyID: String?, challenge: String?) throws(PlatformError) -> Data {
        guard let keyID, let challenge else { throw PlatformError(text: "the assertion failed") }
        let attest = attest
        let hash = Self.hash(challenge)
        return try waited(within: Self.patience) { () throws(PlatformError) in
            try await attest.generateAssertion(keyID, clientDataHash: hash)
        }.get()
    }

    public func forgetKey() {
        _ = items.delete(service: service, account: Self.slot)
    }

    /// SHA-256 of the challenge's text, as the relay checks it.
    static func hash(_ challenge: String) -> Data {
        Data(SHA256.hash(data: Data(challenge.utf8)))
    }
}
