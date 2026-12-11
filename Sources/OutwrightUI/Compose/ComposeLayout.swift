// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// Where compose puts its toolbar. On a phone on its side the keyboard leaves little height, so the
/// toolbar goes into the header's row (which has width to spare) and the text keeps the height.
enum ComposeLayout: Equatable {
    case toolbarBelow
    case toolbarInHeader

    static func of(height: UserInterfaceSizeClass?) -> ComposeLayout {
        height == .compact ? .toolbarInHeader : .toolbarBelow
    }

    /// On a phone on its side the recipients and subject fold into one line while the text is
    /// written in (it has the keyboard), unless that line was tapped open.
    static func foldsFields(height: UserInterfaceSizeClass?, writing: Bool, unfolded: Bool) -> Bool {
        height == .compact && writing && !unfolded
    }
}
