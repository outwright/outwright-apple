// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// The mail list: the header, conversations by day, swipes, pull to refresh, and the
/// floating Drafts / New mail capsule; a long press starts selection mode, with its own bar.
struct InboxView: View {
    @Bindable var app: AppModel
    @Bindable var model: InboxModel
    @Binding var path: [String]
    /// Beside the open message on a wide screen: a tap selects the row instead of opening it.
    var selects = false
    @AppStorage(SettingsKeys.focusedInbox) private var focusedInbox = true
    // Read so a change in Settings redraws the rows' swipes.
    @AppStorage(SettingsKeys.swipeLeading) private var swipeRight = SwipeAction.leadingDefault.rawValue
    @AppStorage(SettingsKeys.swipeTrailing) private var swipeLeft = SwipeAction.trailingDefault.rawValue
    @Environment(\.undoToastRoom) private var toastRoom
    /// The size of the floating actions at the foot, so the status line stands beside them.
    @State private var actionsSize = CGSize.zero
    /// The conversations to move, while the folder picker is open.
    @State private var moving: Chosen?
    /// The conversations to delete for good, while the question is asked.
    @State private var deletingForGood: Chosen?

    var body: some View {
        VStack(spacing: 0) {
            InboxHeader(app: app, inbox: model)
            if model.failed || app.pendingMail.failed {
                ProblemBanner(text: L10n.string(DeviceKind.naming("Mail couldn't be read from this phone's storage.")))
            }
            if app.engineStatus == .gone {
                ProblemBanner(
                    text: L10n.string(
                        "Outwright stopped working in the background. It starts again when you return to the app."))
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
                .accessibilityHint(Text(ui: "Tap to dismiss"))
            }
            if app.draftNotKept != nil {
                Button { app.draftNotKept = nil } label: {
                    ProblemBanner(text: L10n.string("A message you were writing could not be kept as a draft."))
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(ui: "Tap to dismiss"))
            }
            if app.refreshFailed {
                Button { app.refreshFailed = false } label: {
                    ProblemBanner(text: L10n.string("Your mail server could not be asked. Try again."))
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(ui: "Tap to dismiss"))
            }
            NotSavedBanner(app: app)
            if app.push.doNotDisturbNotTold {
                Button { app.push.doNotDisturbNotTold = false } label: {
                    ProblemBanner(text: L10n.string("Notifications couldn't be changed. Try again."))
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(ui: "Tap to dismiss"))
            }
            AttentionBanners(app: app)
            list
        }
        .background(Theme.background)
        .modifier(WorkStatusFoot(app: app, hidden: toastRoom > 0 || model.isSelecting, beside: actionsSize))
        .overlay(alignment: .bottomTrailing) {
            Group {
                if model.isSelecting {
                    SelectionBar(
                        model: model, delete: { delete(model.selection) }, move: { moving = Chosen(model.selection) })
                } else {
                    FloatingActions(app: app)
                }
            }
            .onGeometryChange(for: CGSize.self, of: \.size) { actionsSize = $0 }
            .padding(.trailing, 16)
            .padding(.bottom, 12 + toastRoom)
            .animation(.snappy, value: toastRoom)
            .animation(.snappy, value: model.isSelecting)
        }
        .sheet(item: $moving, onDismiss: { app.openPending() }, content: { chosen in
            let targets = model.moveTargets(chosen.ids)
            let newFolder = targets.first.flatMap { app.newFolder(account: $0.folder.account) }
            MovePicker(choices: targets.map(MoveChoice.init), newFolder: newFolder) { folder in
                withAnimation { model.move(chosen.ids, to: folder) }
            }
            .sheetSize(.card)
        })
        .closesForEvents(isOpen: moving != nil) { moving = nil }
        .closesForQuit($deletingForGood)
        .confirmationDialog(
            Text(ui: "Delete for good?"), isPresented: Binding(
                get: { deletingForGood != nil }, set: { if !$0 { deletingForGood = nil } }),
            titleVisibility: .visible, presenting: deletingForGood
        ) { chosen in
            Button(role: .destructive) {
                withAnimation { model.deleteForGood(chosen.ids) }
            } label: {
                Text(ui: "Delete for good")
            }
            .accessibilityIdentifier("inbox.deleteForGood")
        } message: { _ in
            Text(ui: "It can't be brought back.")
        }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .onChange(of: app.scope) { _, scope in model.scope = scope }
        .onChange(of: focusedInbox, initial: true) { _, isOn in model.isFocusedInboxOn = isOn }
    }

    /// Delete: through the undo window, or for good once asked where it is for good.
    private func delete(_ ids: Set<String>) {
        if model.needsConfirmation(for: .delete) {
            deletingForGood = Chosen(ids)
        } else {
            withAnimation { model.delete(ids) }
        }
    }

    private var list: some View {
        List {
            // The top of what is held, with pages let go of above it: while it is in sight, they are read again.
            if model.hasMoreAbove {
                MailListEdge(inbox: model, edge: .top, style: .regular)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Theme.background)
            }
            ForEach(Array(model.sections.enumerated()), id: \.element.id) { index, section in
                Section {
                    ForEach(section.rows) { row in
                        rowView(row, label: section.labels[row.id] ?? "")
                    }
                } header: {
                    MailDayHeader(section: section, isFirst: index == 0, style: .regular)
                }
            }
            // The end of the list: while it is in sight, more is shown, and older mail fetched.
            MailListEdge(inbox: model, edge: .end, style: .regular)
                .listRowSeparator(.hidden)
                .listRowBackground(Theme.background)
                .accessibilityIdentifier("inbox.end")
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 90, for: .scrollContent)
        .refreshable { await model.refresh() }
        .openSyncSpinner(model.syncsOnOpen)
        .overlay { MailListEmpty(app: app, inbox: model, style: .regular) }
    }

    private func rowView(_ row: MailRow, label: String) -> some View {
        let isChosen = model.selection.contains(row.id)
        let isOpenBeside = selects && model.selected == row.id
        return MessageRowView(
            row: row, label: label,
            accountColor: model.accountColor(row.account).map(Theme.avatarColor),
            isSelected: model.isSelecting ? isChosen : nil)
            .contentShape(Rectangle())
            .onTapGesture { tap(row) }
            // Where there are windows (the Mac), a double-click opens the conversation in one of its own.
            .simultaneousGesture(
                TapGesture(count: 2).onEnded { openInWindow(row) }, isEnabled: app.capabilities.windows)
            .onLongPressGesture(minimumDuration: 0.4) { withAnimation(.snappy) { model.beginSelecting(row.id) } }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { tap(row) }
            .accessibilityAction(named: Text(ui: "Select")) { model.beginSelecting(row.id) }
            .accessibilityIdentifier("inbox.row")
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 16))
            .listRowBackground(isChosen || (isOpenBeside && !model.isSelecting) ? Theme.selectedRow : Theme.background)
            .accessibilityAddTraits(isOpenBeside ? .isSelected : [])
            .listRowSeparator(.hidden)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if !model.isSelecting { swipeButton(.trailing, row) }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if !model.isSelecting { swipeButton(.leading, row) }
            }
    }

    private func tap(_ row: MailRow) {
        if model.isSelecting {
            withAnimation(.snappy) { model.toggleSelection(row.id) }
        } else if model.folderKind == .drafts {
            // A draft opens in compose, to go on writing it.
            app.compose(.draft(row.id))
        } else if selects {
            model.selected = row.id
        } else {
            path.append(row.id)
        }
    }

    /// A double-click: a message opens in a window (a draft has opened in compose with the first click).
    private func openInWindow(_ row: MailRow) {
        guard !model.isSelecting, model.folderKind != .drafts else { return }
        app.openMessageWindow(row.id)
    }

    /// The button a swipe from `edge` shows, as Settings chose it; none for None.
    @ViewBuilder private func swipeButton(_ edge: SwipeEdge, _ row: MailRow) -> some View {
        let action = model.swipeAction(edge)
        switch action {
        case .none:
            EmptyView()
        case .delete:
            if model.needsConfirmation(for: .delete) {
                Button { delete([row.id]) } label: { ModuleLabel("Delete", systemImage: Icons.delete) }
                    .tint(Theme.delete)
            } else {
                Button(role: .destructive) { delete([row.id]) } label: {
                    ModuleLabel("Delete", systemImage: Icons.delete)
                }
                .tint(Theme.delete)
            }
        case .move:
            Button { moving = Chosen([row.id]) } label: { ModuleLabel("Move", systemImage: Icons.move) }
                .tint(Theme.move)
        case .archive, .flag, .read, .junk:
            Button {
                withAnimation { model.swipe(edge, on: row.id) }
            } label: {
                swipeLabel(action, row)
            }
            .tint(action.tint)
        }
    }

    @ViewBuilder private func swipeLabel(_ action: SwipeAction, _ row: MailRow) -> some View {
        switch action {
        case .archive: ModuleLabel("Archive", systemImage: Icons.archive)
        case .flag where row.flagged: ModuleLabel("Unflag", systemImage: Icons.unflag)
        case .flag: ModuleLabel("Flag", systemImage: Icons.flag)
        case .read where !row.unread: ModuleLabel("Mark as unread", systemImage: Icons.unread)
        case .read: ModuleLabel("Mark as read", systemImage: Icons.markRead)
        case .junk where model.folderKind == .junk:
            ModuleLabel("Not junk", systemImage: Icons.folder(MailFolderKind.inbox))
        case .junk: ModuleLabel("Junk", systemImage: Icons.junk)
        case .delete, .move, .none: EmptyView()
        }
    }
}

/// Conversations an action waits on (the folder picker, a question), by their rows.
struct Chosen: Identifiable {
    let id = UUID()
    let ids: Set<String>

    init(_ ids: Set<String>) {
        self.ids = ids
    }
}
