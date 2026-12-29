// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// A folder change as the drawer and the Mac's sidebar make it: the sheet that names or moves a
/// folder, the folder waiting for the owner to confirm its delete, and what a change ran into.
@MainActor @Observable
final class FolderEditFlow {
    var sheet: FolderSheet?
    var deleting: (folder: MailFolder, warning: DeleteWarning)?
    var problem: String?

    func start(_ edit: FolderEdit, on folder: MailFolder, app: AppModel, drawer: DrawerModel) {
        switch edit {
        case .newSubfolder: sheet = .create(parent: folder, account: folder.account)
        case .rename: sheet = .rename(folder)
        case .move: sheet = .move(folder)
        case .delete:
            // Asked at once; the engine's question, with the server's count, fills in when it comes.
            deleting = (folder, .unknown)
            let edits = app.folderEdits
            Task {
                let asked = await edits.askDelete(folder)
                guard deleting?.folder.id == folder.id else { return }
                switch asked {
                case .ask(let warning):
                    deleting = (folder, warning)
                case .problem(let problem):
                    deleting = nil
                    self.problem = problem
                case .done:
                    deleting = nil
                    app.leaveVanishedFolder()
                    drawer.reload()
                }
            }
        }
    }
}

/// A folder's own changes in its menu: new subfolder, rename, move, delete, as the engine allows
/// them, and why they wait while a change is still on its way.
struct FolderEditMenuItems: View {
    let folder: MailFolder
    let flow: FolderEditFlow
    let app: AppModel
    let drawer: DrawerModel

    var body: some View {
        if drawer.isWaiting(folder.account) {
            Text(ui: "Your last folder change is still on its way to the server.")
                .accessibilityIdentifier("drawer.folderMenu.waiting")
        }
        ForEach(app.folderEdits.actions(for: folder)) { edit in
            Button(role: edit == .delete ? .destructive : nil) {
                flow.start(edit, on: folder, app: app, drawer: drawer)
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
}

extension View {
    /// The folder sheet, the delete confirm and the problem a folder change ran into, over a view
    /// that changes folders with `flow`.
    func folderEditing(
        _ flow: FolderEditFlow, app: AppModel, drawer: DrawerModel, inDrawer: Bool = false
    ) -> some View {
        modifier(FolderEditing(flow: flow, app: app, drawer: drawer, inDrawer: inDrawer))
    }
}

private struct FolderEditing: ViewModifier {
    @Bindable var flow: FolderEditFlow
    let app: AppModel
    @Bindable var drawer: DrawerModel
    let inDrawer: Bool

    func body(content: Content) -> some View {
        content
            .sheet(item: $flow.sheet) { sheetView($0).sheetSize(.card) }
            .closesForEvents(isOpen: flow.sheet != nil, inDrawer: inDrawer) { flow.sheet = nil }
            .closesForQuit($flow.sheet)
            .closesForQuit($flow.problem)
            .alert(
                Text(ui: "The folder couldn't be changed."),
                isPresented: Binding(
                    get: { flow.problem != nil || drawer.problem != nil },
                    set: { if !$0 { flow.problem = nil; drawer.problem = nil } }),
                presenting: flow.problem ?? drawer.problem
            ) { _ in
                Button { flow.problem = nil; drawer.problem = nil } label: { Text(ui: "OK") }
            } message: { problem in
                Text(problem)
            }
            .closesForQuit($flow.deleting)
            .confirmationDialog(
                Text(ui: "Delete folder?"),
                isPresented: Binding(get: { flow.deleting != nil }, set: { if !$0 { flow.deleting = nil } }),
                titleVisibility: .visible, presenting: flow.deleting
            ) { chosen in
                Button(role: .destructive) {
                    let folder = chosen.folder
                    Task {
                        flow.problem = await app.deleteFolder(folder)
                        drawer.reload()
                    }
                } label: {
                    Text(ui: "Delete")
                }
                .accessibilityIdentifier("folderEdit.delete")
            } message: { chosen in
                Text(chosen.warning.message(FolderNames.name(chosen.folder)))
            }
    }

    @ViewBuilder private func sheetView(_ sheet: FolderSheet) -> some View {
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

    /// A change shows at once.
    private func reloading(_ problem: String?) async -> String? {
        if problem == nil { await drawer.refresh() }
        return problem
    }
}
