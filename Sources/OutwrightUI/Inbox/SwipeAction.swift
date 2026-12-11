// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// What a swipe on a mail row does: one of the seven, chosen per edge in Settings.
public enum SwipeAction: String, CaseIterable, Sendable {
    case delete, archive, flag, read, move, junk, none

    /// What a swipe from the left edge does until the owner chooses (Flag), and from the right (Delete).
    public static let leadingDefault = SwipeAction.flag
    public static let trailingDefault = SwipeAction.delete

    /// The name in Settings' pickers.
    var title: LocalizedStringKey {
        switch self {
        case .delete: "Delete"
        case .archive: "Archive"
        case .flag: "Flag"
        case .read: "Mark as read"
        case .move: "Move"
        case .junk: "Junk"
        case .none: "None"
        }
    }

    /// What the swipe does, to finish Help's "Swipe left on a message to …".
    var helpPhrase: String {
        switch self {
        case .delete: L10n.string("delete it")
        case .archive: L10n.string("archive it")
        case .flag: L10n.string("flag or unflag it")
        case .read: L10n.string("mark it read or unread")
        case .move: L10n.string("move it to another folder")
        case .junk: L10n.string("report it as junk")
        case .none: ""
        }
    }

    /// The symbol it is shown with.
    var icon: String {
        switch self {
        case .delete: Icons.delete
        case .archive: Icons.archive
        case .flag: Icons.flagOutline
        case .read: Icons.markRead
        case .move: Icons.move
        case .junk: Icons.junk
        case .none: Icons.close
        }
    }

    /// The colour of its swipe button (Delete's is the view's own).
    var tint: Color {
        switch self {
        case .archive: Theme.archive
        case .flag: Theme.flag
        case .junk: Theme.junk
        case .move: Theme.move
        case .delete: Theme.delete
        case .read, .none: Theme.read
        }
    }
}

/// The edge of a row a swipe starts from.
public enum SwipeEdge: Sendable {
    case leading, trailing
}
