// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// Why sealing or opening a setup file failed (frozen from OutwrightSetup). Cases carry no secret.
enum SetupError: Error, Equatable, Sendable {
    /// The bytes are not what the format says, or a value is out of its valid range.
    case malformed
    /// A size or cost the file (or a caller) asks for is above what is accepted.
    case tooLarge
    /// A version or algorithm this build does not support.
    case unsupported
    /// The passphrase does not open the file.
    case wrongPassphrase
}
