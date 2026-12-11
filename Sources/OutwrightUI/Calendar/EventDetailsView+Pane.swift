// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// An event's details in a sheet of their own, or in the Mac window's pane beside the calendar.
extension EventDetailsView {
    /// The details in a sheet of their own, or in the Mac's pane.
    @ViewBuilder var framed: some View {
        if closesPane != nil {
            VStack(spacing: 0) {
                paneBar
                Divider()
                details
            }
        } else {
            NavigationStack {
                details
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar { toolbar }
            }
        }
    }

    /// The pane's own bar: Edit, and Close.
    private var paneBar: some View {
        HStack(spacing: 12) {
            Spacer()
            if model.canEdit {
                Button {
                    if model.isSeries { seriesAction = .edit } else { edit(.event) }
                } label: {
                    Text(ui: "Edit")
                }
            }
            Button { close() } label: { Image(systemName: Icons.close) }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(ui: "Close"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// The details go: the sheet is dismissed, or the pane emptied.
    func close() {
        if let closesPane { closesPane() } else { dismiss() }
    }
}
