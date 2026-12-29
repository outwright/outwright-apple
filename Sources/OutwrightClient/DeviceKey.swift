// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// The device's own P-256 key, made in its security chip, which signs for the device and never leaves
/// it. A build that has one gives it through its composition; the open build gives none. Before the
/// first unlock it throws `PlatformCodes.locked`.
public protocol DeviceKey: Sendable {
    /// The public key, uncompressed (X9.63, 65 bytes).
    func publicKey() throws(PlatformError) -> Data
    /// The ECDSA signature over the SHA-256 of `message`, r and s of 32 bytes each.
    func sign(_ message: Data) throws(PlatformError) -> Data
    /// Drops the key; the next use makes another.
    func replace() throws(PlatformError)
}
