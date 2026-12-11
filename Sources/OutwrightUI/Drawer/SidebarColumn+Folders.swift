// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Making, renaming, moving and deleting folders from the drawer.
extension SidebarColumn {
    var edits: FolderEdits { app.folderEdits }

    @ViewBuilder func folderSheetView(_ sheet: FolderSheet) -> some View {
        switch sheet {
        case let .create(parent, account):
            FolderNameSheet(title: L10n.string(parent == nil ? "New folder" : "New subfolder"), initial: "") { name in
                switch await edits.create(named: name, in: parent, account: account) {
                case .done:
                    await model.refresh()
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

    /// A change made in the drawer shows at once.
    func reloading(_ problem: String?) async -> String? {
        if problem == nil {
            await model.refresh()
        }
        return problem
    }

    /// Long-press actions on a folder in its account's tree.
    @ViewBuilder func folderMenu(_ folder: MailFolder) -> some View {
        if model.isWaiting(folder.account) {
            Text(ui: "Your last folder change is still on its way to the server.")
                .accessibilityIdentifier("drawer.folderMenu.waiting")
        }
        ForEach(edits.actions(for: folder)) { edit in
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
            .accessibilityIdentifier("drawer.folderMenu.\(edit.rawValue)")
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
            let edits = edits
            Task {
                let asked = await edits.askDelete(folder)
                guard deleting?.folder.id == folder.id else { return }
                switch asked {
                case .ask(let warning):
                    deleting = (folder, warning)
                case .problem(let problem):
                    deleting = nil
                    folderProblem = problem
                case .done:
                    deleting = nil
                    app.leaveVanishedFolder()
                    model.reload()
                }
            }
        }
    }

    /// The row at the end of an account's folders that makes a new top-level folder.
    /// While a folder change waits for the server it is greyed out and says why.
    func newFolderRow(_ account: String) -> some View {
        let waiting = model.isWaiting(account)
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                folderSheet = .create(parent: nil, account: account)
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
