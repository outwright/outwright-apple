// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import OutwrightClient

/// What the owner can do to a folder from the drawer.
public enum FolderEdit: String, Identifiable, Sendable {
    case newSubfolder, rename, move, delete
    public var id: String { rawValue }
}

/// What deleting a folder takes with it on the server, as far as it can be asked.
public enum DeleteWarning: Equatable, Sendable {
    case count(Int)
    /// Offline, or the server didn't say.
    case unknown
}

/// How asking to delete a folder went: the engine's question, to show as the owner's choice; a
/// problem to show; or deleted already (the engine asked nothing).
public enum FolderDeleteAsk: Equatable, Sendable {
    case ask(DeleteWarning)
    case problem(String)
    case done
}

/// Making, renaming, moving and deleting the owner's folders, on the engine: each change is made
/// there at once and reaches the server through the account's queue, one folder change of an
/// account at a time.
@MainActor public struct FolderEdits {
    let app: AppModel

    /// What the folder offers: the folders the app relies on, and a folder holding one, are only
    /// given subfolders, and none is made under the Inbox (the drawer never shows one there).
    /// Nothing while another folder change of the account waits for the server.
    public func actions(for folder: MailFolder) -> [FolderEdit] {
        guard !app.isFolderChangeWaiting(folder.account) else { return [] }
        let takesSubfolders = folder.kind != .inbox
        let holdsSpecial = app.foldersHoldingSpecial(of: folder.account).contains(folder.id)
        guard folder.kind == .other, !holdsSpecial else {
            return takesSubfolders ? [.newSubfolder] : []
        }
        return (takesSubfolders ? [.newSubfolder] : []) + [.rename, .move, .delete]
    }

    /// Where the folder can move: its account's folders that take subfolders, but not itself or
    /// what is under it.
    public func moveDestinations(for folder: MailFolder) -> [MailFolderNode] {
        let all = folders(of: folder.account)
        return DrawerModel.tree(all).filter { node in
            node.folder.id != folder.id && node.folder.kind != .inbox && !Self.isUnder(node.folder, folder, among: all)
        }
    }

    /// Makes a folder under `parent`, or at the top of the account.
    public func create(named name: String, in parent: MailFolder?, account: String) async -> MailFolderOutcome {
        let name = Self.trimmed(name)
        await settlePending()
        let made = await app.onEngineResult { client throws(ClientError) in
            try await client.createFolder(account: account, name: name, parent: parent?.id)
        }
        switch made {
        case .success(let folder):
            await app.reloadEngineFolders()
            return .done(folder.id)
        case .failure(let error):
            await app.reloadEngineFolders()
            return .problem(AppModel.folderProblem(error))
        }
    }

    /// Renames the folder where it stands. Returns the problem to show, or nil.
    public func rename(_ folder: MailFolder, to name: String) async -> String? {
        let name = Self.trimmed(name)
        return await change { client throws(ClientError) in try await client.renameFolder(folder.id, name: name) }
    }

    /// Moves the folder under `parent`, or to the top when nil. Returns the problem to show, or nil.
    public func move(_ folder: MailFolder, under parent: MailFolder?) async -> String? {
        await change { client throws(ClientError) in try await client.moveFolder(folder.id, parent: parent?.id) }
    }

    /// Asks the engine to delete the folder: what it would ask the owner, how many messages go
    /// with it on the server. Nothing is deleted.
    public func askDelete(_ folder: MailFolder) async -> FolderDeleteAsk {
        let asked = await app.onEngineResult { client throws(ClientError) in try await client.deleteFolder(folder.id) }
        switch asked {
        case .success:
            await app.reloadEngineFolders()
            return .done
        case .failure(let error):
            guard let deletion = MailFolderDeletion(error) else { return .problem(AppModel.folderProblem(error)) }
            return .ask(deletion.messages.map(DeleteWarning.count) ?? .unknown)
        }
    }

    /// Deletes the folder, its subfolders and their mail, the owner having said yes. Returns the
    /// problem to show, or nil.
    public func delete(_ folder: MailFolder) async -> String? {
        await change { client throws(ClientError) in try await client.deleteFolder(folder.id, chosen: true) }
    }

    // MARK: - Helpers

    /// The move or delete waiting out its undo window goes to the engine first, so what it moves
    /// out of a folder is out before the folder changes.
    private func settlePending() async {
        await app.pendingMail.commitNow().value
    }

    private func change(_ body: @Sendable (EngineClient) async throws(ClientError) -> some Sendable) async -> String? {
        await settlePending()
        let done = await app.onEngineResult(body)
        await app.reloadEngineFolders()
        switch done {
        case .success: return nil
        case .failure(let error): return AppModel.folderProblem(error)
        }
    }

    private func folders(of account: String) -> [MailFolder] {
        app.engineFolders.filter { $0.account == account }
    }

    private static func trimmed(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether `folder` is somewhere under `top`, by the parents the engine names.
    static func isUnder(_ folder: MailFolder, _ top: MailFolder, among all: [MailFolder]) -> Bool {
        let byID = Dictionary(all.map { ($0.id, $0) }) { first, _ in first }
        var above = folder.parent
        var steps = 0
        while let parent = above, steps <= all.count {
            if parent == top.id { return true }
            above = byID[parent]?.parent
            steps += 1
        }
        return false
    }

    /// Each account's folders with a special folder somewhere under them, by the parents the engine
    /// names: every special folder's parents marked once, walking up as `isUnder` does.
    static func holdingSpecial(_ folders: [MailFolder]) -> [String: Set<String>] {
        var held: [String: Set<String>] = [:]
        for (account, all) in Dictionary(grouping: folders, by: \.account) {
            let byID = Dictionary(all.map { ($0.id, $0) }) { first, _ in first }
            var holders: Set<String> = []
            for special in all where special.kind != .other {
                var above = special.parent
                var steps = 0
                while let parent = above, steps <= all.count {
                    holders.insert(parent)
                    above = byID[parent]?.parent
                    steps += 1
                }
            }
            held[account] = holders
        }
        return held
    }
}

extension AppModel {
    var folderEdits: FolderEdits { FolderEdits(app: self) }

    /// The account's folders that hold a special folder, worked out once per change of the folders:
    /// each folder's menu asks, so it must not walk every folder of the account for each.
    func foldersHoldingSpecial(of account: String) -> Set<String> {
        let folders = engineFolders
        if let held = specialHolders { return held[account] ?? [] }
        let held = FolderEdits.holdingSpecial(folders)
        specialHolders = held
        return held[account] ?? []
    }

    /// True while a folder change of the engine's account waits for the server: one at a time.
    func isFolderChangeWaiting(_ account: String) -> Bool {
        folderChanges.waiting.contains(account)
    }

    /// Deletes the folder, the owner having said yes; when it, or a folder under it, was in view,
    /// All inboxes opens instead. Returns the problem to show, or nil.
    @discardableResult
    func deleteFolder(_ folder: MailFolder) async -> String? {
        let problem = await folderEdits.delete(folder)
        leaveVanishedFolder()
        return problem
    }

    /// The folder in view is gone (deleted here, or a folder made here that the server refused):
    /// All inboxes opens instead.
    func leaveVanishedFolder() {
        if case .folder(let folder) = scope, !engineFolders.contains(where: { $0.id == folder }) {
            openAllInboxes()
        }
    }

    /// Reads the folder changes waiting and refused again; a refusal come or gone is looked at
    /// again for the banners.
    func reloadFolderChanges() async {
        guard let changes = await onEngine({ client throws(ClientError) in try await client.folderChanges() }) else {
            return
        }
        let refusedBefore = folderChanges.refused
        folderChanges = changes
        if changes.refused != refusedBefore {
            await updateAttention()
        }
    }
}
