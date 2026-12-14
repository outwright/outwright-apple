// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// The install's random id: made once, on first use, and kept in the app's defaults. It names no
/// person or account; the Mac app's check for updates and the usage statistics carry it so an
/// install counts once.
public enum InstallID {
    static let key = "installID"

    public static func current(_ defaults: UserDefaults = .standard) -> String {
        if let kept = defaults.string(forKey: key), UUID(uuidString: kept)?.uuidString.lowercased() == kept {
            return kept
        }
        let made = UUID().uuidString.lowercased()
        defaults.set(made, forKey: key)
        return made
    }
}
