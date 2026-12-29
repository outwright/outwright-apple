// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Making, renaming, moving and deleting folders from the drawer.
extension SidebarColumn {
    /// Long-press actions on a folder in its account's tree.
    func folderMenu(_ folder: MailFolder) -> some View {
        FolderEditMenuItems(folder: folder, flow: folderEdit, app: app, drawer: model)
    }

    /// The row at the end of an account's folders that makes a new top-level folder.
    /// While a folder change waits for the server it is greyed out and says why.
    func newFolderRow(_ account: String) -> some View {
        let waiting = model.isWaiting(account)
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                folderEdit.sheet = .create(parent: nil, account: account)
            } label: {
                FolderRowLabel(icon: Icons.newFolder, name: L10n.string("New folder"), unread: 0, isCurrent: false)
            }
            .buttonStyle(.plain)
            .disabled(waiting)
            .accessibilityIdentifier("drawer.newFolder")
            if waiting {
                Text(ui: "Your last folder change is still on its way to the server.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
    }
}
