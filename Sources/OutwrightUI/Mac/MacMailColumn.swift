// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import Observation
import OutwrightClient
import SwiftUI

/// Mail's list in the Mac window: the folder's conversations by day, chosen by click, ⌘-click and
/// ⇧-click as in any Mac list; the one chosen opens in the reading pane, a double-click or Return in
/// a window of its own (a draft in compose). A right-click acts on the rows chosen, as the menu bar's
/// Message menu and the toolbar do. No swipes: those are the phone's.
struct MacMailColumn: View {
    @Bindable var app: AppModel
    @Bindable var inbox: InboxModel
    @Bindable var selection: MacMailSelection
    @Bindable var commands: MacMailCommands
    let conversations: MacConversations
    /// Whether the column is the one in view: kept, hidden, under another section's, it offers the
    /// window none of its commands or keys.
    var isShown = true

    var body: some View {
        VStack(spacing: 0) {
            MacMailBanners(app: app, inbox: inbox)
            header
            Divider()
            // A view of its own: what the column alone reads (the selection's commands, Move's
            // picker, the undo bar) never draws the rows again.
            MacMailList(app: app, inbox: inbox, selection: selection, commands: commands, conversations: conversations)
                .overlay { MailListEmpty(app: app, inbox: inbox, style: .dense) }
                .overlay(alignment: .bottom) { MacUndoBar(app: app) }
        }
        // Next and Previous Message in a message's own window read the list's rows on the key press.
        .onAppear { app.mailListed = { [inbox] in inbox.sections.flatMap { $0.rows.map(\.id) } } }
        .onChange(of: inbox.sections, initial: true) { _, sections in
            let rows = sections.flatMap(\.rows)
            selection.rowsChanged(rows, scrolledAway: inbox.scrolledAway)
            conversations.rowsChanged(rows)
        }
        // The open conversation stays in a filtered list while it is read (opening it marks it read).
        .onChange(of: selection.conversation, initial: true) { _, open in inbox.selected = open }
        .onChange(of: focusedInbox, initial: true) { _, isOn in inbox.isFocusedInboxOn = isOn }
        .focusedSceneValue(\.mailCommands, isShown ? commands.target : nil)
        .focusedSceneValue(
            \.macListKeys,
            isShown
                ? MacListKeys { key in commands.apply(MacKeyboard.handle(key, in: commands.keys(selection.rows))) }
                : nil)
        .sheet(item: $commands.moving, onDismiss: { app.openPending() }, content: { chosen in
            let targets = inbox.moveTargets(chosen.ids)
            let newFolder = targets.first.flatMap { app.newFolder(account: $0.folder.account) }
            MovePicker(choices: targets.map(MoveChoice.init), newFolder: newFolder) { folder in
                inbox.move(chosen.ids, to: folder)
            }
            .sheetSize(.card)
        })
        .closesForEvents(isOpen: commands.moving != nil) { commands.moving = nil }
        .closesForQuit($commands.moving)
        .closesForQuit($commands.deletingForGood)
        .confirmationDialog(
            Text(ui: "Delete for good?"), isPresented: Binding(
                get: { commands.deletingForGood != nil }, set: { if !$0 { commands.deletingForGood = nil } }),
            titleVisibility: .visible, presenting: commands.deletingForGood
        ) { chosen in
            Button(role: .destructive) { inbox.deleteForGood(chosen.ids) } label: { Text(ui: "Delete for good") }
        } message: { _ in
            Text(ui: "It can't be brought back.")
        }
    }

    @AppStorage(SettingsKeys.focusedInbox) private var focusedInbox = true

    /// Focused and Other where the Inbox is sorted so, and the filter.
    private var header: some View {
        HStack(spacing: 12) {
            if inbox.showsFocusedOther {
                // Without animation: the table shows the other list at once rather than animating
                // every row's move from the one before.
                Picker(selection: Binding(get: { inbox.inboxClass }, set: { chosen in
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { inbox.inboxClass = chosen }
                })) {
                    Text(ui: "Focused").tag(MailFocus.focused)
                    Text(ui: "Other").tag(MailFocus.other)
                } label: {
                    Text(ui: "Focused")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("inbox.focusedOther")
            }
            Spacer(minLength: 0)
            FilterMenu(filter: $inbox.filter) { inbox.markAllRead() }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .fixedSize()
                .accessibilityIdentifier("inbox.filter")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// A line of Mail's list in the Mac window: a conversation's row, one of its messages while it is
/// open, or the line saying its messages could not be read.
enum MacListItem: Identifiable {
    case row(MailRow)
    case message(MailRow, MailRow)
    case failed(MailRow)

    var id: String {
        switch self {
        case .row(let row): row.id
        case .message(let row, let message): row.id + "/" + message.id
        case .failed(let row): row.id + "/failed"
        }
    }
}

/// The rows of Mail's list in the Mac window, by day: drawn again when the rows change, not when
/// the selection's commands, a sheet or the undo bar do.
struct MacMailList: View {
    let app: AppModel
    let inbox: InboxModel
    @Bindable var selection: MacMailSelection
    let commands: MacMailCommands
    let conversations: MacConversations

    var body: some View {
        List(selection: $selection.rows) {
            // The top of what is held, with pages let go of above it: while it is in sight, they are read again.
            if inbox.hasMoreAbove {
                MailListEdge(inbox: inbox, edge: .top, style: .dense)
                    .selectionDisabled()
            }
            ForEach(inbox.sections) { section in
                Section {
                    // One item a line, an open conversation's messages and its problem lines among the
                    // rows: the table finds each line at once, where a row holding its own lines made
                    // it walk every row's group to find one.
                    ForEach(items(section)) { item in
                        switch item {
                        case .row(let row):
                            rowView(row, label: section.labels[row.id] ?? "")
                                .tag(row.id)
                                // Onto a folder in the sidebar: the rows chosen with it go along.
                                .draggable(commands.drag([row.id])
                                    ?? MessageDrag(account: row.account, ids: [row.id], folders: [row.folder]))
                        case .message(let row, let message):
                            MacThreadMessageRow(
                                message: message, label: inbox.label(message),
                                isShown: selection.conversation == row.id && selection.message == message.id
                            ) {
                                conversations.choose(message.id, in: row)
                            }
                            .selectionDisabled()
                        case .failed:
                            ProblemBanner(text: L10n.string("Something went wrong with this conversation. Try again."))
                                .selectionDisabled()
                        }
                    }
                } header: {
                    MailDayHeader(section: section, isFirst: false, style: .dense)
                }
            }
            // The end of the list: while it is in sight, more is shown, and older mail fetched.
            MailListEdge(inbox: inbox, edge: .end, style: .dense)
                .selectionDisabled()
        }
        .listStyle(.inset)
        // The folder on screen syncs because it was opened: shown over the top of the list, as a pull
        // shows it on the phone, moving no row.
        .overlay(alignment: .top) {
            WaitIndicator(inbox.syncsOnOpen)
                .controlSize(.small)
                .padding(.top, 6)
                .accessibilityIdentifier("mac.openSync")
        }
        .contextMenu(forSelectionType: String.self) { ids in
            menu(ids)
        } primaryAction: { ids in
            // A double-click, or Return.
            commands.apply(MacKeyboard.handle(.open, in: commands.keys(ids)))
        }
        // Plain Delete on the list (never a menu key, which would take Backspace from every field).
        .onDeleteCommand { commands.apply(MacKeyboard.handle(.delete, in: commands.keys(selection.rows))) }
        // Edit › Copy (⌘C): the chosen messages as text.
        .onCopyCommand { MacListCopy.items(MacListCopy.text(selection.chosenRows)) }
        .accessibilityIdentifier("mac.mailList")
    }

    /// The lines of a day: each row, followed by its conversation's messages while it is open and a
    /// problem line when they could not be read.
    private func items(_ section: DaySection) -> [MacListItem] {
        var out: [MacListItem] = []
        out.reserveCapacity(section.rows.count)
        for row in section.rows {
            out.append(.row(row))
            for message in conversations.messages(of: row) { out.append(.message(row, message)) }
            if conversations.readFailed(row) { out.append(.failed(row)) }
        }
        return out
    }

    /// A row: what it shows is kept with the rows (its label) or as its inputs change (the Drafts and
    /// Junk folders), and the row is drawn again only when one of them is another (`equatable`), not
    /// on every update of the list; what its commands may do is worked out as the row is drawn.
    private func rowView(_ row: MailRow, label: String) -> some View {
        MacMessageRow(
            row: row, label: label, accountColor: inbox.accountColor(row.account).map(Theme.avatarColor),
            expanded: row.threadCount > 1 ? conversations.isExpanded(row) : nil,
            toggle: { Task { await conversations.toggle(row) } },
            folder: MacRowFolder(
                isDrafts: commands.drafts.contains(row.folder), isJunk: commands.junk.contains(row.folder)),
            perform: { commands.perform($0, on: [row.id]) })
        .equatable()
    }

    /// The right-click menu: the same commands as the Message menu, on the rows right-clicked.
    @ViewBuilder private func menu(_ ids: Set<String>) -> some View {
        let actions = commands.actions(ids)
        if ids.count == 1, inbox.folderKind != .drafts {
            Button { commands.open(ids) } label: { Text(ui: "Open in a new window") }
            Divider()
        }
        item("Reply", Icons.reply, .reply, ids, actions)
        item("Reply all", Icons.replyAll, .replyAll, ids, actions)
        item("Forward", Icons.forward, .forward, ids, actions)
        Divider()
        item("Move", Icons.move, .move, ids, actions)
        item("Archive", Icons.archive, .archive, ids, actions)
        item("Delete", Icons.delete, .delete, ids, actions)
        Divider()
        item("Mark as read", Icons.markRead, .markRead, ids, actions)
        item("Mark as unread", Icons.unread, .markUnread, ids, actions)
        let flagged = actions.isFlagged
        item(flagged ? "Unflag" : "Flag", flagged ? Icons.unflag : Icons.flagOutline, .flag, ids, actions)
    }

    private func item(
        _ title: LocalizedStringKey, _ icon: String, _ command: MailCommand, _ ids: Set<String>, _ actions: MailActions
    ) -> some View {
        let target = MailCommandTarget(actions: actions) { commands.perform($0, on: ids) }
        return Button { target(command) } label: { ModuleLabel(title, systemImage: icon) }
            .disabled(!target.allows(command))
    }
}

/// What the Mac's mail commands do to the list's rows, for the list, its right-click menu, the
/// toolbar and the menu bar alike: the engine's changes through the list, Move's folder picker and
/// the question before a delete for good.
@MainActor @Observable
final class MacMailCommands {
    @ObservationIgnored let app: AppModel
    @ObservationIgnored let inbox: InboxModel
    @ObservationIgnored let selection: MacMailSelection
    /// The conversations to move, while the folder picker is open.
    var moving: Chosen?
    /// The conversations to delete for good, while the question is asked.
    var deletingForGood: Chosen?

    /// The Drafts and the Junk folders' ids: set when the folders change, never when a count does.
    private(set) var drafts: Set<String> = []
    private(set) var junk: Set<String> = []

    init(app: AppModel, inbox: InboxModel, selection: MacMailSelection) {
        self.app = app
        self.inbox = inbox
        self.selection = selection
        followFolders()
    }

    /// Keeps `drafts` and `junk` as the folders are; a change of a folder's count changes neither.
    private func followFolders() {
        let (drafts, junk) = withObservationTracking { () -> (Set<String>, Set<String>) in
            let folders = app.engineFolders
            return (
                Set(folders.filter { $0.kind == .drafts }.map(\.id)), Set(folders.filter { $0.kind == .junk }.map(\.id))
            )
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followFolders() }
        }
        if drafts != self.drafts { self.drafts = drafts }
        if junk != self.junk { self.junk = junk }
    }

    /// The commands on the rows chosen.
    var target: MailCommandTarget {
        let ids = selection.rows
        // The chosen rows are kept by the selection as they change: this looks at those alone.
        let actions = selection.actions(drafts: drafts, junk: junk, own: ownAddresses)
        return MailCommandTarget(actions: actions, subject: ids) { [weak self] command in
            self?.perform(command, on: ids)
        }
    }

    /// What the commands may do with these rows.
    func actions(_ ids: Set<String>) -> MailActions {
        MailActions(selection: MailSelection(
            rows: inbox.rows(ids), draftFolders: drafts, junkFolders: junk, ownAddresses: ownAddresses))
    }

    /// Every address the owner's accounts send as, lowercased: their mail's sender is never blocked.
    private var ownAddresses: Set<String> {
        app.engineAccounts.reduce(into: []) { $0.formUnion($1.ownAddresses) }
    }

    /// The list as the keys see it, with `chosen` the rows chosen.
    func keys(_ chosen: Set<String>) -> MacKeyState {
        MacKeyState(rows: selection.listed.map(\.id), selection: chosen, searching: false)
    }

    /// What a key does to the list.
    func apply(_ effect: MacKeyEffect) {
        switch effect {
        case .delete(let ids): delete(ids)
        case .openWindow(let id): open([id])
        case .select(let id): selection.rows = [id]
        case .none, .focusSearch, .leaveSearch: break
        }
    }

    func perform(_ command: MailCommand, on ids: Set<String>) {
        let actions = actions(ids)
        switch command {
        case .reply, .replyAll, .forward:
            if let kind = actions.replyTarget.flatMap(command.answer) { app.compose(kind) }
        case .delete: delete(ids)
        case .archive: inbox.archive(ids)
        case .markRead: inbox.markRead(ids, true)
        case .markUnread: inbox.markRead(ids, false)
        case .flag: inbox.toggleFlag(ids)
        case .move: moving = Chosen(ids)
        case .reportJunk, .reportPhishing, .notJunk: command.report.map { inbox.report(ids, $0) }
        case .blockSender: inbox.blockSender(ids)
        }
    }

    /// Delete: through the undo window, or for good once asked where it is for good (Deleted).
    func delete(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        if inbox.needsConfirmation(for: .delete) {
            deletingForGood = Chosen(ids)
        } else {
            inbox.delete(ids)
        }
    }

    /// A double-click or Return: one message opens in a window of its own; a draft in compose.
    func open(_ ids: Set<String>) {
        guard ids.count == 1, let id = ids.first else { return }
        if inbox.folderKind == .drafts { app.compose(.draft(id)) } else { app.openMessageWindow(id) }
    }
}

/// What stands over the Mac list when something is wrong: the store, the daemon, a draft not kept,
/// and each account's attention.
struct MacMailBanners: View {
    @Bindable var app: AppModel
    let inbox: InboxModel

    var body: some View {
        if inbox.failed || app.pendingMail.failed {
            ProblemBanner(text: L10n.string("Mail couldn't be read from Outwright's daemon."))
        }
        if app.engineStatus == .gone {
            ProblemBanner(text: L10n.string("Outwright's daemon has stopped. It is started again in a moment."))
        }
        if app.engineStatus == .ready, !app.engineTakesAppForOwner {
            ProblemBanner(
                text: L10n.string(
                    """
                    Outwright's daemon can't verify this build of the app, so it asks in a system alert before \
                    each send and refuses some of the app's own actions. A build signed with your own Apple team \
                    doesn't have this.
                    """))
        }
        if app.messageNotSent {
            Button { app.messageNotSent = false } label: {
                ProblemBanner(text: L10n.string("A message wasn't sent. It's in Drafts."))
            }
            .buttonStyle(.plain)
        }
        if app.draftNotKept != nil {
            Button { app.draftNotKept = nil } label: {
                ProblemBanner(text: L10n.string("A message you were writing could not be kept as a draft."))
            }
            .buttonStyle(.plain)
        }
        if app.refreshFailed {
            Button { app.refreshFailed = false } label: {
                ProblemBanner(text: L10n.string("Your mail server could not be asked. Try again."))
            }
            .buttonStyle(.plain)
        }
        NotSavedBanner(app: app)
        AttentionBanners(app: app)
    }
}
#endif
