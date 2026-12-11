// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
public import Observation
public import OutwrightClient

/// A row of the Mac window's sidebar that can be chosen.
public enum MacSidebarItem: Hashable, Sendable {
    /// Every account's Inbox together.
    case allInboxes
    case folder(String)
    /// A folder listed among the favourites; the same folder as `.folder`, highlighted where it was chosen.
    case favorite(String)
}

/// What the window's title says: the folder (or section) in view and its unread count.
public struct MacWindowTitle: Equatable, Sendable {
    public var name: String
    public var unread: Int
}

/// An account in the Mail section of the sidebar, with its folders as a tree.
public struct MacFolderGroup: Identifiable, Equatable, Sendable {
    public var account: EngineAccount
    public var folders: [MacFolderTree]
    public var id: String { account.id }

    /// The same group as the sidebar shows it: the account's id, name and address, and the same
    /// folders. Its sync and its attention, which change all the time, are not shown here.
    public static func == (lhs: MacFolderGroup, rhs: MacFolderGroup) -> Bool {
        lhs.account.id == rhs.account.id && lhs.account.name == rhs.account.name
            && lhs.account.address == rhs.account.address && lhs.folders == rhs.folders
    }
}

/// A folder in the sidebar with the folders under it; nil children: none, so no disclosure.
public struct MacFolderTree: Identifiable, Equatable, Sendable {
    public var folder: MailFolder
    public var children: [MacFolderTree]?
    public var id: String { folder.id }
}

/// What the Mac window shows: which section, and in each its own choice (the folder of Mail, the
/// calendars of Calendar, the address book of Contacts), kept apart so switching back finds it as
/// it was left. The folder is the app's scope, so a notification or a search that opens a folder
/// shows here too.
@MainActor @Observable
public final class MacNavigation {
    @ObservationIgnored let app: AppModel
    @ObservationIgnored let drawer: DrawerModel
    @ObservationIgnored let calendar: CalendarModel?
    @ObservationIgnored let contacts: ContactsModel?
    /// The folder was chosen among the favourites, where its row is then highlighted.
    private var favoriteChosen = false
    /// Each folder's account as last seen, so a folder that went falls back to its own account's Inbox.
    @ObservationIgnored private var accountOf: [String: String] = [:]

    public init(app: AppModel, drawer: DrawerModel, calendar: CalendarModel? = nil, contacts: ContactsModel? = nil) {
        self.app = app
        self.drawer = drawer
        self.calendar = calendar
        self.contacts = contacts
        if let books = contacts?.shownBooks, books.count == 1 { bookSelection = books.first }
        remember()
        app.listenToMail(self)
        drawerReloaded()
        drawer.follow { [weak self] in self?.drawerReloaded() }
    }

    // MARK: Sections

    /// The section shown; the app's tab, so a reminder that opens the calendar shows it here too.
    public var section: Tab { app.selectedTab }

    public func select(section: Tab) {
        app.selectedTab = section
    }

    // MARK: Mail

    /// The folder Mail shows; nil for every account's Inbox.
    public var folder: String? { app.scope.folder }

    /// Shows the folder in Mail; a folder the engine does not have changes nothing.
    public func select(folder: String) {
        guard app.engineFolders.contains(where: { $0.id == folder }) else { return }
        favoriteChosen = false
        remember()
        app.open(folder)
    }

    public func selectAllInboxes() {
        favoriteChosen = false
        app.openAllInboxes()
    }

    /// The sidebar's highlighted row: the folder in view, among the favourites when chosen there.
    /// None when there is nothing to show (no folder at all, or the folder is not there).
    public var sidebarSelection: MacSidebarItem? {
        get {
            switch app.scope {
            case .allAccounts:
                return hasInbox ? .allInboxes : nil
            case .folder(let id):
                guard let shown = known[id] else { return nil }
                return favoriteChosen && shown.favorite ? .favorite(id) : .folder(id)
            }
        }
        set {
            switch newValue {
            case .allInboxes: selectAllInboxes()
            case .folder(let id): select(folder: id)
            case .favorite(let id):
                select(folder: id)
                favoriteChosen = true
            case nil: break
            }
        }
    }

    /// The sidebar section the highlighted row stands in (`MacSidebarSections`), which is kept open
    /// so the folder in view is always seen; nil with nothing highlighted.
    public var sectionInView: String? {
        switch sidebarSelection {
        case .allInboxes, .favorite: return MacSidebarSections.favorites
        case .folder(let id): return known[id]?.account
        case nil: return nil
        }
    }

    /// The favourites of every account, in the drawer's order (their counts in `unread`).
    public private(set) var favorites: [MailFolder] = []

    /// Each account with its folders as a tree (their counts in `unread`, less what a staged move
    /// takes away).
    public private(set) var mailGroups: [MacFolderGroup] = []

    /// Every account's Inbox unread together.
    public private(set) var inboxesUnread = 0

    /// The account to name under a favourite whose name another favourite has too ("Inbox" twice),
    /// by the favourite's id (`DrawerModel.accountNameBelow`).
    public private(set) var accountsBelow: [String: String] = [:]

    /// Some account has an Inbox: All inboxes is offered.
    public private(set) var hasInbox = false

    /// Every folder the engine has, by its id, without its count: what is chosen and named.
    private var known: [String: MailFolder] = [:]

    /// Each folder's count, one observed value per folder: a count that changes draws its own row
    /// again, never the tree.
    @ObservationIgnored private var counts: [String: MacFolderCount] = [:]

    /// The unread count a folder's row shows: none for Sent and Deleted, whose unread mail is not news.
    public func unread(_ folder: MailFolder) -> Int {
        guard folder.kind != .sent, folder.kind != .trash else { return 0 }
        return counts[folder.id]?.unread ?? folder.unread
    }

    /// The drawer reloaded: the tree, the favourites and what is known are set only when they
    /// changed, apart from the counts, of which each changed one is set on its own.
    private func drawerReloaded() {
        var counted: [String: Int] = [:]
        func bare(_ folder: MailFolder) -> MailFolder {
            counted[folder.id] = folder.unread
            var folder = folder
            folder.unread = 0
            return folder
        }
        let groups = drawer.accounts.map { account in
            let flat = (drawer.editableFolders.first { $0.kind == .account(account.id) }?.folders ?? []).map(bare)
            return MacFolderGroup(account: account, folders: Self.nest(flat, depth: drawer.depth))
        }
        let shownFavorites = drawer.sections.first { $0.kind == .favorites }?.folders ?? []
        let below = Dictionary(
            shownFavorites.compactMap { folder in drawer.accountNameBelow(folder).map { (folder.id, $0) } },
            uniquingKeysWith: { first, _ in first })
        let favorites = shownFavorites.map(bare)
        let unread = drawer.editableFolders.flatMap(\.folders).filter { $0.kind == .inbox }.reduce(0) { $0 + $1.unread }
        let known = Self.uncounted(app.engineFolders)
        let hasInbox = known.values.contains { $0.kind == .inbox }
        change(\.mailGroups, to: groups)
        change(\.favorites, to: favorites)
        change(\.accountsBelow, to: below)
        change(\.inboxesUnread, to: unread)
        change(\.known, to: known)
        change(\.hasInbox, to: hasInbox)
        keep(counted)
    }

    /// Sets the value only when it is another, so what reads it is drawn again only then.
    private func change<Value: Equatable>(_ path: ReferenceWritableKeyPath<MacNavigation, Value>, to value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    /// The folders by id, without their counts.
    private static func uncounted(_ folders: [MailFolder]) -> [String: MailFolder] {
        var known: [String: MailFolder] = [:]
        for folder in folders where known[folder.id] == nil {
            var folder = folder
            folder.unread = 0
            known[folder.id] = folder
        }
        return known
    }

    /// Each folder's count set where it changed, a folder that went dropped.
    private func keep(_ counted: [String: Int]) {
        for (id, count) in counted {
            if let cell = counts[id] {
                if cell.unread != count { cell.unread = count }
            } else {
                counts[id] = MacFolderCount(count)
            }
        }
        for id in counts.keys where counted[id] == nil { counts[id] = nil }
    }

    /// A list in tree order with each folder's depth, nested: each folder takes the deeper ones that
    /// follow it as its children.
    static func nest(_ flat: [MailFolder], depth: (MailFolder) -> Int) -> [MacFolderTree] {
        var index = flat.startIndex
        return level(flat, from: &index, depth: 0, of: depth)
    }

    private static func level(
        _ flat: [MailFolder], from index: inout Int, depth current: Int, of depth: (MailFolder) -> Int
    ) -> [MacFolderTree] {
        var trees: [MacFolderTree] = []
        while index < flat.endIndex {
            let folder = flat[index]
            let level = depth(folder)
            if level < current, !trees.isEmpty { break }
            index += 1
            let below = index < flat.endIndex && depth(flat[index]) > level
                ? Self.level(flat, from: &index, depth: level + 1, of: depth) : []
            trees.append(MacFolderTree(folder: folder, children: below.isEmpty ? nil : below))
        }
        return trees
    }

    // MARK: Calendar and Contacts

    /// The calendars shown; every calendar while none is unticked.
    public var calendarSelection: Set<String> {
        get { calendar?.shownCalendars ?? Set(calendar?.everyCalendar.map(\.id) ?? []) }
        set {
            guard let calendar else { return }
            let every = Set(calendar.everyCalendar.map(\.id))
            calendar.shownCalendars = newValue.isEmpty || newValue == every ? nil : newValue
        }
    }

    /// Ticks a calendar, or unticks it.
    public func toggle(calendar id: String) {
        var shown = calendarSelection
        if shown.remove(id) == nil { shown.insert(id) }
        calendarSelection = shown
    }

    /// The address book Contacts lists; nil lists every book.
    public var bookSelection: String? {
        didSet {
            guard bookSelection != oldValue else { return }
            contacts?.shownBooks = bookSelection.map { [$0] }
        }
    }

    /// The event whose details stand in the calendar's detail pane: the one shown while the calendar is.
    public var eventInPane: EventRequest? { section == .calendar ? app.eventToShow : nil }

    /// The event shown as a sheet over the window: one shown from elsewhere (Mail, Contacts).
    public var eventSheet: EventRequest? { section == .calendar ? nil : app.eventToShow }

    // MARK: Title

    /// The window's title: the folder and its unread count in Mail, the section's name elsewhere.
    public var title: MacWindowTitle {
        switch section {
        case .calendar: return MacWindowTitle(name: L10n.string("Calendar"), unread: 0)
        case .contacts: return MacWindowTitle(name: L10n.string("Contacts"), unread: 0)
        case .mail:
            guard let id = folder else { return MacWindowTitle(name: L10n.string("Inbox"), unread: inboxesUnread) }
            guard let shown = known[id] else { return MacWindowTitle(name: L10n.string("Inbox"), unread: 0) }
            return MacWindowTitle(name: FolderNames.name(shown), unread: unread(shown))
        }
    }

    // MARK: Following the engine

    /// The folder in view went (deleted on another device, or with its account): Mail falls back to
    /// its account's Inbox, else to every Inbox. The section shown stays.
    func folderMayHaveGone() {
        defer { remember() }
        guard case .folder(let id) = app.scope, !app.engineFolders.contains(where: { $0.id == id }) else { return }
        favoriteChosen = false
        let account = accountOf[id]
        if let inbox = app.engineFolders.first(where: { $0.account == account && $0.kind == .inbox }) {
            app.scope = .folder(inbox.id)
        } else {
            app.scope = .allAccounts
        }
    }

    private func remember() {
        accountOf = Dictionary(app.engineFolders.map { ($0.id, $0.account) }) { first, _ in first }
    }
}

/// A folder's unread count in the sidebar, observed on its own.
@Observable @MainActor
final class MacFolderCount {
    var unread: Int
    init(_ unread: Int) { self.unread = unread }
}

extension MacNavigation: MailListener {
    func mailChanged(_ change: MailBroadcast) {}

    func foldersChanged(account: String) {
        folderMayHaveGone()
    }

    func engineStarted() {
        folderMayHaveGone()
    }
}
#endif
