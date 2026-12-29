// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import OutwrightClient
import SwiftUI

/// The folders' own changes from the sidebar: a favourite or not, new, renamed, moved, deleted.
extension MacMailSidebar {
    /// A folder's right-click menu: a favourite or not, and the folder's own changes.
    @ViewBuilder func folderMenu(_ folder: MailFolder) -> some View {
        Button {
            var ids = Set(navigation.favorites.map(\.id))
            if folder.favorite { ids.remove(folder.id) } else { ids.insert(folder.id) }
            Task { await drawer.setFavorites(ids) }
        } label: {
            if folder.favorite {
                Label(L10n.string("Remove from Favorites"), systemImage: "star.slash")
            } else {
                Label(L10n.string("Add to Favorites"), systemImage: "star")
            }
        }
        Divider()
        FolderEditMenuItems(folder: folder, flow: folderEdit, app: app, drawer: drawer)
    }
}
#endif
