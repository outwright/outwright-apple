// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Keeps a folder, and all it holds, out of the phone's backups (iCloud's and a computer's): the
/// engine's home, which is synced again from the servers, so a backup of it only exposes the mailbox.
public struct PhoneBackups: Sendable {
    public init() {}

    /// Keeps the folder at dir out of the backups.
    public func exclude(_ dir: String?) throws(PlatformError) {
        guard let dir, !dir.isEmpty else { throw PlatformError(text: "no folder") }
        // The property is set on a missing folder too, so it is looked at first.
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir, isDirectory: &folder), folder.boolValue else {
            throw PlatformError(text: "not a folder")
        }
        var url = URL(filePath: dir, directoryHint: .isDirectory)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try url.setResourceValues(values)
        } catch {
            throw PlatformError(text: "the folder could not be kept out of backups [\((error as NSError).code)]")
        }
    }
}
