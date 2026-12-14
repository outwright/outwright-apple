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

/// The call an App Attest failure came from, as its code names it.
enum AttestCall: String, Sendable {
    case key, attest, assert
}

/// An App Attest failure as the engine reads it: its text ends in its code, in square brackets,
/// `attest.<call>.<reason>` (lower-case letters, digits, '_', '.' and '-', the diagnostics
/// journal's code shape).
enum AttestFailure {
    /// The failure of call for reason, with text before its code.
    static func error(_ call: AttestCall, _ reason: String, text: String) -> PlatformError {
        PlatformError(text: "\(text) [attest.\(call.rawValue).\(reason)]")
    }

    /// DeviceCheck's error of call, by its code.
    static func error(_ call: AttestCall, from error: any Error, text: String) -> PlatformError {
        Self.error(call, reason(of: error), text: text)
    }

    /// The reason DeviceCheck's error gives; `other` for anything else.
    static func reason(of error: any Error) -> String {
        guard let error = error as? DCError else { return "other" }
        switch error.code {
        case .featureUnsupported: return "feature_unsupported"
        case .invalidInput: return "invalid_input"
        case .invalidKey: return "invalid_key"
        case .serverUnavailable: return "server_unavailable"
        case .unknownSystemFailure: return "unknown_system_failure"
        @unknown default: return "other"
        }
    }

    /// Whether the failure is DeviceCheck's word that the key is not one the system has.
    static func isInvalidKey(_ error: PlatformError) -> Bool {
        error.text.hasSuffix(".invalid_key]")
    }
}

/// DeviceCheck's App Attest service.
public struct SystemAttestService: AttestService {
    public init() {}

    public var isSupported: Bool { DCAppAttestService.shared.isSupported }

    public func generateKey() async throws(PlatformError) -> String {
        do {
            return try await DCAppAttestService.shared.generateKey()
        } catch {
            throw AttestFailure.error(.key, from: error, text: "no App Attest key")
        }
    }

    public func attestKey(_ keyID: String, clientDataHash: Data) async throws(PlatformError) -> Data {
        do {
            return try await DCAppAttestService.shared.attestKey(keyID, clientDataHash: clientDataHash)
        } catch {
            throw AttestFailure.error(.attest, from: error, text: "the attestation failed")
        }
    }

    public func generateAssertion(_ keyID: String, clientDataHash: Data) async throws(PlatformError) -> Data {
        do {
            return try await DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: clientDataHash)
        } catch {
            throw AttestFailure.error(.assert, from: error, text: "the assertion failed")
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
            throw AttestFailure.error(.key, "keychain_\(status)", text: "the keychain answered \(status)")
        case .make:
            break
        }
        guard attest.isSupported else {
            throw AttestFailure.error(.key, "unsupported", text: "App Attest is not supported here")
        }
        let attest = attest
        let id = try waited(within: Self.patience, timeout: Self.timeout(.key)) { () throws(PlatformError) in
            try await attest.generateKey()
        }.get()
        _ = items.delete(service: service, account: Self.slot)
        let added = items.add(service: service, account: Self.slot, value: Data(id.utf8))
        // A key not kept would be made again next time, and the relay would not know it.
        guard added == errSecSuccess else {
            throw AttestFailure.error(.key, "keychain_\(added)", text: "the keychain answered \(added)")
        }
        return id
    }

    public func attest(_ keyID: String?, challenge: String?) throws(PlatformError) -> Data {
        guard let keyID, let challenge else {
            throw AttestFailure.error(.attest, "invalid_input", text: "the attestation failed")
        }
        let attest = attest
        let hash = Self.hash(challenge)
        return try forgettingAnInvalidKey(
            waited(within: Self.patience, timeout: Self.timeout(.attest)) { () throws(PlatformError) in
                try await attest.attestKey(keyID, clientDataHash: hash)
            })
    }

    public func assert(_ keyID: String?, challenge: String?) throws(PlatformError) -> Data {
        guard let keyID, let challenge else {
            throw AttestFailure.error(.assert, "invalid_input", text: "the assertion failed")
        }
        let attest = attest
        let hash = Self.hash(challenge)
        return try forgettingAnInvalidKey(
            waited(within: Self.patience, timeout: Self.timeout(.assert)) { () throws(PlatformError) in
                try await attest.generateAssertion(keyID, clientDataHash: hash)
            })
    }

    /// The outcome's value, or its failure; a key the system no longer has (a restore to another
    /// device) is dropped first, so the next `keyID` makes a new one.
    private func forgettingAnInvalidKey(_ outcome: Result<Data, PlatformError>) throws(PlatformError) -> Data {
        switch outcome {
        case .success(let data):
            return data
        case .failure(let error):
            if AttestFailure.isInvalidKey(error) { forgetKey() }
            throw error
        }
    }

    /// App Attest not answering call within `patience`.
    private static func timeout(_ call: AttestCall) -> PlatformError {
        AttestFailure.error(call, "timeout", text: "no answer")
    }

    public func forgetKey() {
        _ = items.delete(service: service, account: Self.slot)
    }

    /// SHA-256 of the challenge's text, as the relay checks it.
    static func hash(_ challenge: String) -> Data {
        Data(SHA256.hash(data: Data(challenge.utf8)))
    }
}
