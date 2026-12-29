// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI

/// The close button every app's sheet has: an ✕ that only closes, for a sheet left without anything
/// to finish. A sheet with an action of its own keeps that action beside it.
public struct CloseButton: View {
    private let action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        Button(action: action) { Image(systemName: Icons.close) }
            .accessibilityLabel(Text(ui: "Close"))
            .accessibilityIdentifier("sheet.close")
    }
}
