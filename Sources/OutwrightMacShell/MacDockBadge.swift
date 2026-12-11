// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AppKit

/// The Dock icon's unread number on the Mac, set on the Dock tile: unlike the notification centre's
/// badge it needs no notification permission, so the app keeps no notification entry of its own
/// (the daemon's notices have theirs).
public enum MacDockBadge {
    /// The most the Dock shows; past it, this and a plus.
    static let most = 9_999

    /// Shows `count` on the Dock icon; none for nothing unread.
    @MainActor
    public static func set(_ count: Int) {
        NSApp.dockTile.badgeLabel = label(for: count)
    }

    /// The Dock's label for `count`: nil for none.
    static func label(for count: Int) -> String? {
        guard count > 0 else { return nil }
        return count > most ? "\(most)+" : String(count)
    }
}
