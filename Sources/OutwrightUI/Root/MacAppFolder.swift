// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// The Mac app's own folder in Application Support, for what is the app's and not the daemon's (the
/// statistics choice): named by the bundle identifier, never `Outwright`, which is the daemon's home
/// (shared with the command line and agents, and moved by `OUTWRIGHT_HOME` in development). A bundle
/// identifier unfit to name a folder gives none, and what would be kept there (the statistics) is off.
public enum MacAppFolder {
    public static func url(applicationSupport: URL, bundleIdentifier: String) -> URL? {
        let usable = !bundleIdentifier.isEmpty && bundleIdentifier.utf8.count <= 255
            && bundleIdentifier.lowercased() != "outwright"
            && bundleIdentifier.unicodeScalars.allSatisfy {
                $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "." || $0 == "-")
            }
            && !bundleIdentifier.hasPrefix(".") && !bundleIdentifier.contains("..")
        guard usable else { return nil }
        return applicationSupport.appending(path: bundleIdentifier, directoryHint: .isDirectory)
    }

    /// The folder, made if missing and readable by its owner only; nil when it cannot be made.
    public static func make(applicationSupport: URL, bundleIdentifier: String) -> URL? {
        let folder = url(applicationSupport: applicationSupport, bundleIdentifier: bundleIdentifier)
        guard let folder else { return nil }
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            return folder
        } catch { return nil }
    }
}
