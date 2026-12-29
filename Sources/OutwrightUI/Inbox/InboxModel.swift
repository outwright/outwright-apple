// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
public import OutwrightClient

/// The mail list of a folder, or of every account's Inbox: Focused or Other, a filter, by day, as
/// the engine lists it, kept current by its broadcasts.
@Observable @MainActor
public final class InboxModel {
    @ObservationIgnored let app: AppModel
    @ObservationIgnored let refresher: @MainActor () async -> Void
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored let calendar: Calendar
    /// The labels of the messages listed under an open conversation's row, worked out once a day.
    @ObservationIgnored private var rowLabels = RowLabels()
    @ObservationIgnored let defaults: UserDefaults
    /// The move or delete waiting out its undo window: its rows are left out.
    @ObservationIgnored public let pending: PendingMail

    public var scope: MailScope {
        didSet {
            guard scope != oldValue else { return }
            selected = nil
            selection = []
            let old = ListKey(scope: oldValue, focus: focus(scope: oldValue), filter: filter)
            folderKindMayHaveChanged()
            openSyncMayHaveChanged()
            switchList(from: old)
        }
    }
    /// The message beside the list on a wide screen. When it leaves the list, the next one takes its place.
    public var selected: String?
    /// The rows chosen in selection mode (a long press starts it); empty: not selecting.
    public var selection: Set<String> = []

    /// Whether the message is a row of the list.
    public func shows(_ message: String) -> Bool {
        grouping.contains(message)
    }
    /// Settings › Focused Inbox: when off, an Inbox shows both classes and no Focused/Other control.
    public var isFocusedInboxOn: Bool {
        didSet {
            guard isFocusedInboxOn != oldValue else { return }
            let old = focus(scope: scope, focusedInboxOn: oldValue)
            switchList(from: ListKey(scope: scope, focus: old, filter: filter))
        }
    }
    public var inboxClass: MailFocus = .focused {
        didSet {
            guard inboxClass != oldValue else { return }
            listChosen(from: ListKey(scope: scope, focus: focus(scope: scope, inboxClass: oldValue), filter: filter))
        }
    }
    public var filter: MailListFilter = .all {
        didSet {
            guard filter != oldValue else { return }
            listChosen(from: ListKey(scope: scope, focus: focus, filter: oldValue))
        }
    }
    /// The owner chose another list (a filter, Focused or Other): the open message goes when it is not in it.
    @ObservationIgnored var dropsHidden = false
    /// Rows shown at least: a page more each time the end of the list is reached.
    public internal(set) var limit: Int
    /// Rows in a page, and the most pages held: a test sets them small, so a short list crosses both.
    @ObservationIgnored let pageSize: Int
    @ObservationIgnored let heldMost: Int
    public static let page = 200
    /// The most pages the list holds at once: scrolled far, it lets go of the pages furthest from
    /// what is shown and reads them again by their cursors when they come back into view, so what is
    /// drawn never grows with how far the owner scrolled.
    public static let pagesHeld = 3
    /// The pages held, top first (`HeldPage`).
    @ObservationIgnored var heldPages: [HeldPage] = []
    /// The pages let go of above the held ones, the nearest last.
    @ObservationIgnored var pagesAbove: [HeldPage] = []
    /// The rows let go of because they were scrolled far away: they have not left the list, so a
    /// selection keeps them and an action on it acts on them.
    @ObservationIgnored public internal(set) var scrolledAway: Set<String> = []
    /// Those rows as they were let go of, by id.
    @ObservationIgnored var awayRows: [String: MailRow] = [:]
    /// Pages were let go of above: the top of what is shown reads them again.
    public internal(set) var hasMoreAbove = false
    /// Counts the pages read again above (what the top of the list follows).
    public internal(set) var aboveReads = 0
    /// Older mail is being fetched from the servers for the end of the list.
    public internal(set) var isLoadingOlder = false
    @ObservationIgnored var serverMayHaveMore = true
    /// The rows the engine has given, newest first, where its next page starts and where the last
    /// page read started.
    @ObservationIgnored var list = RowList()
    @ObservationIgnored var next: String?
    @ObservationIgnored var lastPage: String?
    /// The lists shown before, kept to show at once when shown again.
    @ObservationIgnored let cache = ListCache()
    /// What is shown, by day, kept as rows change.
    @ObservationIgnored var grouping = DayGrouping()
    /// What was shown before a switch to a list with nothing kept: its read follows the open message from it.
    @ObservationIgnored var followFrom: DayGrouping?
    /// The open conversation's row kept in a filtered list it left only because it was read.
    @ObservationIgnored var keptOpen: MailRow?
    /// The rows left out because a staged move or delete is about them, as last shown.
    @ObservationIgnored var shownHidden: Set<String> = []
    public internal(set) var sections: [DaySection] = [] {
        // The first rows as shown, read and flag state with them, so a mark or a flag is a new list,
        // and which switch shows them, so a list switched to shows as new even with the rows it kept;
        // an empty list is no content shown (a first sync's Inbox before its mail).
        didSet {
            guard !sections.isEmpty else { return }
            PerfMarks.shown(.list, content: [String(switches)] + sections.lazy.flatMap(\.rows).prefix(20).map { row in
                "\(row.id) \(row.unread) \(row.flagged)"
            })
        }
    }
    /// The kind of folder in view; nil for every account's Inbox. Worked out when the list or the
    /// folders change, never on every read.
    public private(set) var folderKind: MailFolderKind?
    /// Each account's colour where the rows mix accounts (All inboxes with more than one); empty else.
    public internal(set) var accountColors: [String: Int] = [:]
    /// The engine failed the last time it was asked.
    public internal(set) var failed = false
    public private(set) var isRefreshing = false { didSet { openSyncMayHaveChanged() } }
    /// What the list does now (a change, a refetch), one after another.
    @ObservationIgnored var work: Task<Void, Never>?
    /// The load of the list in view: a switch cancels it, and runs its own ahead of `work`.
    @ObservationIgnored var loading: Task<Void, Never>?
    /// Counts the list's loads: a merge begun before a later load is dropped.
    @ObservationIgnored var loads = 0
    /// Counts the switches to another list: what was queued for the one before does nothing.
    @ObservationIgnored var switches = 0
    /// The threads waiting to be fetched again together, and whether their read is queued.
    @ObservationIgnored var refetching = Refetching()

    struct Refetching {
        var threads: Set<String> = []
        var removed: Set<String> = []
        var queued = false
    }

    public init(
        app: AppModel, scope: MailScope, calendar: Calendar = .autoupdatingCurrent,
        now: @escaping () -> Date = Date.init, refresher: @escaping @MainActor () async -> Void = {},
        defaults: UserDefaults = .standard, pending: PendingMail? = nil,
        page: Int = InboxModel.page, pagesHeld: Int = InboxModel.pagesHeld
    ) {
        self.app = app
        pageSize = page
        heldMost = pagesHeld
        limit = page
        self.pending = pending ?? app.pendingMail
        self.defaults = defaults
        isFocusedInboxOn = defaults.object(forKey: SettingsKeys.focusedInbox) as? Bool ?? true
        self.scope = scope
        self.calendar = calendar
        self.now = now
        self.refresher = refresher
        self.pending.watch(self)
        app.listenToMail(self)
        folderKind = Self.kind(of: scope, in: app.engineFolders)
        openSyncMayHaveChanged()
        followAccountColors()
        followClock()
        reload()
    }

    /// The list is empty because the mail is still on its way: the engine has not yet said which
    /// accounts there are (a launch, until it answers), or the account in view, or any of them when
    /// all are shown, has not ended its first sync yet.
    public var waitsForMail: Bool {
        guard sections.isEmpty else { return false }
        guard app.engineAccountsRead else { return true }
        if let account = app.engineAccountInView { return app.isFirstSync(account.id) }
        if case .folder = scope { return false }
        return app.engineAccounts.contains { app.isFirstSync($0.id) }
    }

    /// The engine syncs the folder on screen because the owner opened it: the list shows the
    /// spinner a pull shows, unless a pull is on (its own spinner shows). The engine's other syncs
    /// of the folder stay on the status line. Worked out when the engine's work, the list or a pull
    /// changes, and set only when it flips, so the engine's progress never redraws the list.
    public private(set) var syncsOnOpen = false

    func openSyncMayHaveChanged() {
        let now: Bool
        if !isRefreshing, case .folder(let folder) = scope {
            now = app.engineActivity.values.contains { activity in
                activity.work.contains { $0.opened && $0.kind == .sync && $0.folder == folder }
            }
        } else {
            now = false
        }
        if now != syncsOnOpen { syncsOnOpen = now }
    }

    /// Focused and Other sort an Inbox only, and only while the setting is on.
    public var showsFocusedOther: Bool {
        isFocusedInboxOn && (folderKind == nil || folderKind == .inbox)
    }

    /// Which of the Inbox's mail the engine is asked for.
    var focus: MailListFocus {
        focus(scope: scope)
    }

    /// Which of the Inbox's mail the engine is asked for in `scope`, with `inboxClass` chosen and
    /// Focused Inbox on or off.
    func focus(scope: MailScope, inboxClass: MailFocus? = nil, focusedInboxOn: Bool? = nil) -> MailListFocus {
        let kind = scope == self.scope ? folderKind : Self.kind(of: scope, in: app.engineFolders)
        guard focusedInboxOn ?? isFocusedInboxOn, kind == nil || kind == .inbox else { return .all }
        return (inboxClass ?? self.inboxClass) == .focused ? .focused : .other
    }

    /// The list in view.
    var key: ListKey { ListKey(scope: scope, focus: focus, filter: filter) }

    /// The kind of the scope's folder; nil for every account's Inbox.
    static func kind(of scope: MailScope, in folders: [MailFolder]) -> MailFolderKind? {
        scope.folder.map { id in folders.first { $0.id == id }?.kind ?? .other }
    }

    /// Runs `body` after what the list does now.
    func enqueue(_ body: @escaping @MainActor () async -> Void) {
        let previous = work
        work = Task {
            await previous?.value
            await body()
        }
    }

    /// Waits until what the list was asked to do is done, its load too (for tests, and a pull).
    public func settled() async {
        while true {
            let (changes, load) = (work, loading)
            await changes?.value
            await load?.value
            if work == changes, loading == load { return }
        }
    }

    private func listChosen(from old: ListKey) {
        dropsHidden = true
        switchList(from: old)
    }

    /// The time or day a message of an open conversation shows under its row (a row of the list
    /// carries its own, `DaySection.labels`).
    public func label(_ row: MailRow) -> String {
        rowLabels.label(row.date, now: now(), calendar: calendar)
    }

    /// What a swipe from `edge` does: Settings' choice, or the default when none is made or the stored
    /// value is not one of the actions.
    public func swipeAction(_ edge: SwipeEdge) -> SwipeAction {
        switch edge {
        case .leading:
            defaults.string(forKey: SettingsKeys.swipeLeading).flatMap(SwipeAction.init) ?? SwipeAction.leadingDefault
        case .trailing:
            defaults.string(forKey: SettingsKeys.swipeTrailing).flatMap(SwipeAction.init) ?? SwipeAction.trailingDefault
        }
    }

    /// Whether the action asks first: a delete from Trash is for good.
    public func needsConfirmation(for action: SwipeAction) -> Bool {
        action == .delete && folderKind == .trash
    }

    /// What a swipe from `edge` on the row does, as Settings chose it. Delete, Archive, Junk (Not
    /// junk in Junk) and Move wait out the undo window; Flag and Mark as read are made at once. Move
    /// and a delete that asks first are the view's (a picker, a question), and do nothing here.
    public func swipe(_ edge: SwipeEdge, on message: String) {
        guard let row = row(message) else { return }
        switch swipeAction(edge) {
        case .delete where !needsConfirmation(for: .delete): delete([message])
        case .archive: archive([message])
        case .junk: report([message], folderKind == .junk ? .notJunk : .junk)
        case .flag: now([row]) { _ in .flagged([row.id], !row.flagged) }
        case .read: nowOnConversations([row]) { .read($0, row.unread) }
        case .delete, .move, .none: break
        }
    }

    public func refresh() async {
        isRefreshing = true
        await refresher()
        isRefreshing = false
        reload()
        await settled()
    }
}

extension InboxModel: PendingMailWatcher, MailListener {
    func pendingMailChanged() {
        enqueue { [weak self] in self?.showHidden() }
    }

    /// Moved or deleted by the engine: out of this list, before its broadcast says so.
    func pendingMailCommitted(_ messages: Set<String>) {
        enqueue { [weak self] in self?.drop(messages) }
    }

    func mailChanged(_ change: MailBroadcast) {
        guard listsFolder(change.folder) else { return }
        guard !change.threads.isEmpty else {
            if !change.messages.isEmpty { reload() }
            return
        }
        refetch(threads: change.threads, removed: Set(change.removed))
    }

    func engineStarted() {
        folderKindMayHaveChanged()
        reload()
    }

    func firstSyncEnded(account: String) { reload() }

    func foldersChanged(account: String) {
        folderKindMayHaveChanged()
        // The folder in view may have gone, or become another kind: it is listed again.
        if case .folder(let id) = scope, let folder = app.engineFolders.first(where: { $0.id == id }),
            folder.account != account {
            return
        }
        reload()
    }

    /// Broadcasts were lost: the list in view is read again (every page it holds); a kept list is
    /// read again whenever it is shown.
    func activityChanged() {
        openSyncMayHaveChanged()
    }

    func broadcastsLost() {
        reload()
    }

    /// Whether a broadcast's folder is one this list shows.
    private func listsFolder(_ folder: String) -> Bool {
        switch scope {
        case .folder(let id): folder == id
        case .allAccounts: app.engineFolders.first { $0.id == folder }?.kind == .inbox
        }
    }

    /// The folders were read again, or the scope changed: the kind in view is set only when it is another.
    func folderKindMayHaveChanged() {
        let kind = Self.kind(of: scope, in: app.engineFolders)
        if kind != folderKind { folderKind = kind }
    }
}
