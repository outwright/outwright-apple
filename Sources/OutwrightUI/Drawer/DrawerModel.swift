// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
public import OutwrightClient

/// One block of the drawer's folder list.
public struct DrawerSection: Identifiable, Equatable, Sendable {
    public enum Kind: Hashable, Sendable {
        case favorites
        case account(String)
    }

    public var kind: Kind
    public var folders: [MailFolder]
    public var id: Kind { kind }
}

/// A folder in its account's tree, as the engine has it.
public struct MailFolderNode: Identifiable, Equatable, Sendable {
    public var folder: MailFolder
    /// Steps under the top of the tree.
    public var depth: Int
    public var parent: String?
    public var id: String { folder.id }

    /// Deepest a row is indented; anything further down stands at this depth.
    static let maxIndent = 16

    /// How far the row is indented.
    var indent: Int { min(depth, Self.maxIndent) }
}

/// The drawer: accounts down the side; for the chosen one (or all), Favorites, then its folders,
/// as the engine has them, kept current by its broadcasts.
@Observable @MainActor
public final class DrawerModel {
    @ObservationIgnored let app: AppModel
    /// The move or delete waiting out its undo window: its unread messages leave their folder's count.
    @ObservationIgnored let pending: PendingMail?
    public private(set) var accounts: [EngineAccount] = []
    /// nil: all accounts.
    public var selected: String? {
        didSet { if selected != oldValue { reload() } }
    }
    /// Favorites, then each account's folders as far as they are unfolded.
    public private(set) var sections: [DrawerSection] = []
    /// What went wrong with the owner's last change of the favourites, for the drawer to tell; the
    /// drawer clears it once told.
    public var problem: String?
    /// Told after every reload, at once: what is worked out from the drawer (the Mac sidebar's tree
    /// and counts) follows it in the same turn.
    @ObservationIgnored private var followers: [@MainActor () -> Void] = []
    /// Every folder of each account in view, unfolded or not, in tree order.
    private var trees: [DrawerSection] = []
    private var depths: [String: Int] = [:]
    private var parents: Set<String> = []
    /// Each folder's parent in its tree.
    private var parentOf: [String: String] = [:]
    /// Folders whose subfolders are shown; every other folder starts folded. Kept while the app runs.
    private var expanded: Set<String> = []

    public init(app: AppModel, selected: String?, pending: PendingMail? = nil) {
        self.app = app
        self.pending = pending
        self.selected = selected
        pending?.watch(self)
        app.listenToMail(self)
        reload()
    }

    /// A folder as the drawer counts it: without the unread messages a staged batch takes away.
    private static func counted(_ folder: MailFolder, less staged: [String: Int]) -> MailFolder {
        guard let taken = staged[folder.id] else { return folder }
        var folder = folder
        folder.unread = max(folder.unread - taken, 0)
        return folder
    }

    /// The unread mail of every account's Inbox, for All inboxes (a favourite Inbox counted once).
    var inboxUnread: Int {
        sections.filter { $0.kind != .favorites }.flatMap(\.folders).filter { $0.kind == .inbox }
            .reduce(0) { $0 + $1.unread }
    }

    /// When the account's last sync with the server ended; nil before the first.
    public func syncedAt(_ account: String) -> Date? {
        accounts.first { $0.id == account }?.sync.syncedAt
    }

    public var selectedAccount: EngineAccount? {
        accounts.first { $0.id == selected }
    }

    /// The account to name under a favourite, when favourites of several accounts share its name
    /// ("Inbox" twice): the account's address. nil when the name is unique or one account is in view.
    public func accountNameBelow(_ folder: MailFolder) -> String? {
        guard selected == nil, let favorites = sections.first(where: { $0.kind == .favorites }) else { return nil }
        let name = FolderNames.name(folder)
        let shared = favorites.folders.contains { $0.id != folder.id && FolderNames.name($0) == name }
        guard shared else { return nil }
        return account(of: folder)?.address
    }

    /// The account a folder is of, as the column shows it.
    public func account(of folder: MailFolder) -> EngineAccount? {
        accounts.first { $0.id == folder.account }
    }

    /// Every folder that can be a favourite in this view, with its account, for the editor.
    public var editableFolders: [DrawerSection] {
        trees
    }

    /// How many steps a folder's row is indented under its parents.
    public func depth(_ folder: MailFolder) -> Int {
        min(depths[folder.id] ?? 0, MailFolderNode.maxIndent)
    }

    public func hasSubfolders(_ folder: MailFolder) -> Bool {
        parents.contains(folder.id)
    }

    public func isCollapsed(_ folder: MailFolder) -> Bool {
        parents.contains(folder.id) && !expanded.contains(folder.id)
    }

    /// Folds a folder's subfolders away, or out again.
    public func toggle(_ folder: MailFolder) {
        if expanded.remove(folder.id) == nil {
            expanded.insert(folder.id)
        }
        showUnfolded()
    }

    /// Unfolds every folder above this one, so that its row is shown.
    public func reveal(_ folder: String) {
        var above = parentOf[folder]
        var steps = 0
        while let parent = above, steps <= depths.count {
            expanded.insert(parent)
            above = parentOf[parent]
            steps += 1
        }
        showUnfolded()
    }

    /// Reads the engine's folders again, then shows them.
    public func refresh() async {
        await app.reloadEngineFolders()
        reload()
    }

    /// Whether a folder change of the engine's account waits for the server: no other is offered.
    public func isWaiting(_ account: String) -> Bool {
        app.isFolderChangeWaiting(account)
    }

    /// `follower` is told after every reload from now on.
    func follow(_ follower: @escaping @MainActor () -> Void) {
        followers.append(follower)
    }

    /// Shows the folders the engine last gave. What is the same as before is not set again, so a
    /// broadcast that changed nothing here (most of them) draws nothing again.
    public func reload() {
        let accounts = app.engineAccounts
        if accounts != self.accounts { self.accounts = accounts }
        let shown = accounts.filter { selected == nil || $0.id == selected }
        var favorites: [MailFolder] = []
        var perAccount: [DrawerSection] = []
        var depths: [String: Int] = [:]
        var parents: Set<String> = []
        var parentOf: [String: String] = [:]
        let staged = pending?.current?.unreadTaken ?? [:]
        for account in shown {
            let folders = app.engineFolders.filter { $0.account == account.id }.map { Self.counted($0, less: staged) }
            let tree = Self.tree(folders)
            favorites += tree.map(\.folder).filter(\.favorite)
            perAccount.append(DrawerSection(kind: .account(account.id), folders: tree.map(\.folder)))
            for node in tree {
                depths[node.folder.id] = node.depth
                if let parent = node.parent {
                    parents.insert(parent)
                    parentOf[node.folder.id] = parent
                }
            }
        }
        if perAccount != trees { trees = perAccount }
        if depths != self.depths { self.depths = depths }
        if parents != self.parents { self.parents = parents }
        if parentOf != self.parentOf { self.parentOf = parentOf }
        showUnfolded(favorites: favorites)
        for follower in followers { follower() }
    }

    /// Makes exactly these folders the favourites of the accounts in view; the others in view stop being.
    /// A refusal is kept in `problem` for the drawer to tell.
    public func setFavorites(_ ids: Set<String>) async {
        problem = nil
        var refused: ClientError?
        for section in trees {
            for folder in section.folders where folder.favorite != ids.contains(folder.id) {
                let chosen = ids.contains(folder.id)
                let made = await app.onEngineResult { client throws(ClientError) in
                    try await client.setFavorite(folder.id, chosen)
                }
                if case .failure(let error) = made { refused = error }
            }
        }
        await refresh()
        if let refused { problem = AppModel.folderProblem(refused) }
    }

    /// The account sections from the trees, without what lies under a folded folder, under the
    /// favourites (those given, else those shown); set only when they changed.
    private func showUnfolded(favorites: [MailFolder]? = nil) {
        let favorites = favorites.map { DrawerSection(kind: .favorites, folders: $0) }
            ?? sections.first { $0.kind == .favorites } ?? DrawerSection(kind: .favorites, folders: [])
        let unfolded = [favorites] + trees.map { section in
            var shown: [MailFolder] = []
            var hiddenBelow: Int?
            for folder in section.folders {
                let depth = depths[folder.id] ?? 0
                if let limit = hiddenBelow {
                    if depth > limit { continue }
                    hiddenBelow = nil
                }
                shown.append(folder)
                if isCollapsed(folder) { hiddenBelow = depth }
            }
            return DrawerSection(kind: section.kind, folders: shown)
        }
        if unfolded != sections { sections = unfolded }
    }

    /// The engine's folders as a tree: the top in drawer order, each followed by its subfolders by
    /// name, each under the parent the engine names. The Inbox is never a parent, so servers that
    /// keep every folder under it still show them at the top.
    static func tree(_ folders: [MailFolder]) -> [MailFolderNode] {
        let byID = Dictionary(folders.map { ($0.id, $0) }) { first, _ in first }
        var children: [String: [MailFolder]] = [:]
        var roots: [MailFolder] = []
        for folder in folders {
            if let parent = folder.parent.flatMap({ byID[$0] }), parent.kind != .inbox, parent.id != folder.id {
                children[parent.id, default: []].append(folder)
            } else {
                roots.append(folder)
            }
        }
        var nodes: [MailFolderNode] = []
        var stack = ordered(roots).reversed().map { MailFolderNode(folder: $0, depth: 0, parent: nil) }
        var seen: Set<String> = []
        while let node = stack.popLast() {
            guard seen.insert(node.folder.id).inserted else { continue }
            nodes.append(node)
            let below = ordered(children[node.folder.id] ?? [])
            stack += below.reversed().map { MailFolderNode(folder: $0, depth: node.depth + 1, parent: node.folder.id) }
        }
        return nodes
    }

    static let mailKindOrder: [MailFolderKind] = [.inbox, .drafts, .sent, .archive, .trash, .junk, .other]

    /// System folders in a fixed order, then the rest by name.
    static func ordered(_ folders: [MailFolder]) -> [MailFolder] {
        folders.sorted { first, second in
            let one = mailKindOrder.firstIndex(of: first.kind) ?? mailKindOrder.count
            let two = mailKindOrder.firstIndex(of: second.kind) ?? mailKindOrder.count
            if one != two { return one < two }
            return first.name.localizedStandardCompare(second.name) == .orderedAscending
        }
    }
}

extension DrawerModel: PendingMailWatcher, MailListener {
    func pendingMailChanged() {
        reload()
    }

    func mailChanged(_ change: MailBroadcast) {
        reload()
    }

    func foldersChanged(account: String) {
        reload()
    }

    /// The accounts and folders were read again (a start, a return, an upgrade's handover), maybe
    /// with no broadcast to tell of them: the drawer takes them as they now are.
    func engineStarted() {
        reload()
    }

    func firstSyncEnded(account: String) {
        reload()
    }
}
