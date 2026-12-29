// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// The device's security chip as the engine's secret store may use it: it seals and unseals a small
/// value with a key that never leaves the chip. A build that has one gives it through its
/// composition; the open build gives none. Before the first unlock it throws `PlatformCodes.locked`.
public protocol DeviceChip: Sendable {
    func seal(_ plain: Data) throws(PlatformError) -> Data
    func unseal(_ sealed: Data) throws(PlatformError) -> Data
}
