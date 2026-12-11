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
        if drawer.isWaiting(folder.account) {
            Text(ui: "Your last folder change is still on its way to the server.")
        }
        ForEach(app.folderEdits.actions(for: folder)) { edit in
            Button(role: edit == .delete ? .destructive : nil) {
                start(edit, on: folder)
            } label: {
                switch edit {
                case .newSubfolder: Label(L10n.string("New subfolder"), systemImage: Icons.newFolder)
                case .rename: Label(L10n.string("Rename"), systemImage: Icons.edit)
                case .move: Label(L10n.string("Move"), systemImage: Icons.move)
                case .delete: Label(L10n.string("Delete"), systemImage: Icons.delete)
                }
            }
        }
    }

    func start(_ edit: FolderEdit, on folder: MailFolder) {
        switch edit {
        case .newSubfolder: folderSheet = .create(parent: folder, account: folder.account)
        case .rename: folderSheet = .rename(folder)
        case .move: folderSheet = .move(folder)
        case .delete:
            // Asked at once; the engine's question, with the server's count, fills in when it comes.
            deleting = (folder, .unknown)
            let edits = app.folderEdits
            Task {
                let asked = await edits.askDelete(folder)
                guard deleting?.folder.id == folder.id else { return }
                switch asked {
                case .ask(let warning): deleting = (folder, warning)
                case .problem(let problem):
                    deleting = nil
                    folderProblem = problem
                case .done:
                    deleting = nil
                    app.leaveVanishedFolder()
                    drawer.reload()
                }
            }
        }
    }

    @ViewBuilder func folderSheetView(_ sheet: FolderSheet) -> some View {
        let edits = app.folderEdits
        switch sheet {
        case let .create(parent, account):
            FolderNameSheet(title: L10n.string(parent == nil ? "New folder" : "New subfolder"), initial: "") { name in
                switch await edits.create(named: name, in: parent, account: account) {
                case .done:
                    await drawer.refresh()
                    return nil
                case let .problem(problem):
                    return problem
                }
            }
        case let .rename(folder):
            FolderNameSheet(title: L10n.string("Rename folder"), initial: FolderNames.name(folder)) { name in
                await reloading(await edits.rename(folder, to: name))
            }
        case let .move(folder):
            FolderMoveSheet(destinations: edits.moveDestinations(for: folder)) { parent in
                await reloading(await edits.move(folder, under: parent))
            }
        }
    }

    func reloading(_ problem: String?) async -> String? {
        if problem == nil { await drawer.refresh() }
        return problem
    }
}
#endif
