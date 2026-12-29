// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// Why a platform service refused, in words with no secret in them.
public struct PlatformError: LocalizedError, Sendable, Equatable {
    public let text: String
    /// The failure is a fault of our build (a missing entitlement or permission of the app's), not
    /// the system's or the owner's: it is reported to us.
    public let isBuildFault: Bool

    public init(text: String, isBuildFault: Bool = false) {
        self.text = text
        self.isBuildFault = isBuildFault
    }

    public var errorDescription: String? { text }
}
