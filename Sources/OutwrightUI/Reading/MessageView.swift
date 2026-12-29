// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI

/// A conversation: the round back button, the subject over the messages (in the top bar once it has
/// scrolled away), the messages stacked with the latest open, and the glass action bar. Beside the
/// list on a wide screen, the round button widens it instead.
struct MessageView: View {
    let app: AppModel
    /// Makes the conversation's model, once, when the view is first drawn (`model`).
    let makeModel: () -> ThreadModel
    @State private var madeModel = MadeOnce<ThreadModel>()
    /// Set when the conversation is the pane beside the list: whether the list is hidden.
    var isListHidden: Binding<Bool>?
    /// In the pane: the conversation is gone (the list moves on by itself when it was one of its rows).
    var onGone: () -> Void = {}
    /// In the pane: the list's row for this conversation, which moves to a reply when one comes in.
    var follows: String?
    /// In the Mac's pane: the message to go to, chosen under the conversation's row in the list.
    var shows: MessageChoice?
    /// A window of its own (the Mac): no Back; closing the window closes the conversation.
    var ownWindow = false
    /// The Mac window's reading pane: the window's toolbar and menus act on it, so the conversation
    /// has no action bar and no widen button.
    var inMacPane = false
    /// Gives the menu bar's mail commands; not where the list beside it gives them (the Mac's).
    var publishesCommands = true
    @Environment(\.dismiss) private var dismiss
    @State private var linkToConfirm: LinkTarget?
    @State private var isMoving = false
    @State private var details: MailRow?
    @State private var askingDeleteForGood = false
    /// The subject at the top of the messages has scrolled out of sight: the top bar shows it.
    @State private var subjectAway = false
    /// The height of the place under the bars, half of which a held header may take.
    @State private var pinnedHeight: CGFloat = 0
    /// How tall each message's held header is laid out whole, so one held again starts at its height.
    @State private var heldHeaderHeights: [String: CGFloat] = [:]
    /// What each message's header and body share.
    @State private var looks = ItemLooks()
    /// The Mac's scrolling keys, the pane's once clicked in.
    @State private var paneKeys = PaneKeys()
    @Environment(\.undoToastRoom) private var toastRoom

    var body: some View {
        VStack(spacing: 0) {
            if !pinsHeader {
                topBar
                Divider()
            }
            if model.failed {
                ProblemBanner(text: L10n.string("Something went wrong with this conversation. Try again."))
            }
            if pinsHeader {
                pinned
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        subjectTitle
                            .onGeometryChange(
                                for: Bool.self, of: { $0.frame(in: .scrollView).maxY < 0 },
                                action: { away in withAnimation(.snappy) { subjectAway = away } })
                        items
                    }
                    .padding(.bottom, 100)
                }
            }
        }
        .background(Theme.background)
        .overlay(alignment: .bottom) {
            if !inMacPane {
                ActionBar(app: app, model: model, delete: delete, more: { AnyView(moreMenu) })
                    .padding(.horizontal, 16)
                    .clearOfTabCapsule()
                    .padding(.bottom, 8 + toastRoom)
            }
        }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        // Pushed over the list on a phone, the message has the screen: its action bar stands where
        // the tabs were. Beside the list the tabs stay.
        .toolbar(isListHidden == nil ? .hidden : .automatic, for: .tabBar)
        #endif
        .task {
            await model.open()
            if let shows { await model.show(shows.message) }
        }
        .onChange(of: shows) { _, choice in
            guard let choice else { return }
            Task { await model.show(choice.message) }
        }
        // The menu bar's Message menu acts on this conversation while its window is in front.
        .focusedSceneValue(\.mailCommands, menuCommands)
        #if os(macOS)
        // File › Print (⌘P): the newest message of the conversation whose body is read.
        .focusedSceneValue(\.macPrint, MacPrint(owner: model) { [model] in
            if let content = model.items.last(where: { $0.content != nil })?.content {
                MacMessagePrinting.print(content)
            }
        })
        #endif
        .onChange(of: follows) { _, row in
            guard let row else { return }
            Task { await model.follow(row) }
        }
        .onChange(of: model.isGone) { _, gone in
            guard gone else { return }
            if isListHidden == nil { dismiss() } else { onGone() }
        }
        .sheet(
            item: $linkToConfirm, onDismiss: { app.openPending() },
            content: {
                LinkConfirmation(url: $0.url, phishing: $0.phishing)
                    .presentationDetents([.medium]).sheetSize(.card)
            })
        .sheet(
            isPresented: $isMoving, onDismiss: { app.openPending() },
            content: {
                let folders = model.folders()
                let newFolder = model.latest.flatMap { app.newFolder(account: $0.account) }
                MovePicker(choices: folders.map(MoveChoice.init), newFolder: newFolder) { model.move(to: $0) }
                    .sheetSize(.card)
            })
        .closesForEvents(
            isOpen: linkToConfirm != nil || isMoving || details != nil || askingDeleteForGood, close: closeSheets)
        .confirmationDialog(
            Text(ui: "Delete for good?"), isPresented: $askingDeleteForGood, titleVisibility: .visible
        ) {
            Button(role: .destructive) { model.deleteForGood() } label: { Text(ui: "Delete for good") }
                .accessibilityIdentifier("message.deleteForGood")
        } message: {
            Text(ui: "It can't be brought back.")
        }
        .sheet(item: $details, onDismiss: { app.openPending() }, content: { row in
            MessageDetails(row: row, content: model.items.first { $0.id == row.id }?.content) { address in
                app.pendingPerson = PersonRequest(address: address, account: row.account)
                details = nil
            }
            .presentationDetents([.medium, .large])
            .sheetSize(.card)
        })
    }

    /// The conversation as the mail commands see it.
    private var selection: MailSelection { model.selection }

    /// The Mac's window and reading pane hold the subject (and one message's header) still, as
    /// Outlook does there, and scroll what is under it; the phone scrolls it all, the subject going to
    /// the top bar.
    private var pinsHeader: Bool { inMacPane || ownWindow }

    private var subjectTitle: some View {
        Text(subject)
            .font(.title2.bold())
            .lineLimit(pinsHeader ? 3 : nil)
            .modifier(WholeSubjectOnHover(subject: subject, shown: pinsHeader))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("message.subject")
    }

    /// Room under the last of the messages: the action bar floats over the bottom but in the Mac's pane.
    private var bottomRoom: CGFloat { inMacPane ? 16 : 100 }

    private func itemView(_ item: ThreadItem, part: ThreadItemPart = .whole) -> ThreadItemView {
        ThreadItemView(
            app: app, item: item, model: model, onLink: { linkToConfirm = model.linkTarget($0, in: item.id) },
            onPerson: { showPerson($0, account: item.row.account) },
            menu: { AnyView(messageMenu(item.row)) }, part: part, look: looks.look(item.id))
    }

    private var items: some View {
        ForEach(model.items) { item in
            itemView(item)
            Divider().padding(.leading, 16)
        }
    }

    /// The held header, its height noted as it lays out (for the move when a reply joins, never to
    /// lay it out again).
    private func measuredHeader(_ held: ThreadItem) -> some View {
        itemView(held, part: .header)
            .onGeometryChange(
                for: CGFloat.self, of: { $0.size.height }, action: { heldHeaderHeights[held.id] = $0 })
    }

    /// A command of the menu bar, given on this conversation.
    private func perform(_ command: MailCommand) {
        switch model.perform(command) {
        case .done: break
        case .asksDeleteForGood: askingDeleteForGood = true
        case .picksFolder: isMoving = true
        case .backToList: if isListHidden == nil { dismiss() }
        }
    }

    private func closeSheets() {
        (linkToConfirm, isMoving, details, askingDeleteForGood) = (nil, false, nil, false)
    }

    /// Delete: through the undo window, or for good (from Trash) once asked.
    private func delete() {
        perform(.delete)
    }

    /// Mark unread goes back to the list on a phone; beside the list the row stays selected.
    private func markUnread() {
        perform(.markUnread)
    }
    /// Opens the person card of an address from the message's account's point of view.
    private func showPerson(_ address: MailAddress, account: String) {
        app.personToShow = PersonRequest(address: address, account: account)
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            switch MessageLeading.of(inPane: isListHidden != nil) {
            case .widen:
                let hidden = isListHidden?.wrappedValue ?? false
                GlassIconButton(
                    hidden ? Icons.showList : Icons.fullWidth, label: hidden ? "Show list" : "Show full width"
                ) {
                    withAnimation(.snappy) { isListHidden?.wrappedValue.toggle() }
                }
                .accessibilityIdentifier("message.fullWidth")
            case .back:
                GlassIconButton(Icons.back, label: "Back") { dismiss() }
            }
            Text(subject)
                .font(.headline)
                .lineLimit(1)
                .opacity(subjectAway ? 1 : 0)
                .accessibilityHidden(!subjectAway)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// The ⋯ of one message.
    @ViewBuilder private func messageMenu(_ row: MailRow) -> some View {
        Button { app.compose(.reply(row.id)) } label: { ModuleLabel("Reply", systemImage: Icons.reply) }
        Button { app.compose(.replyAll(row.id)) } label: { ModuleLabel("Reply all", systemImage: Icons.replyAll) }
        Button { app.compose(.forward(row.id)) } label: { ModuleLabel("Forward", systemImage: Icons.forward) }
        Button { details = row } label: { ModuleLabel("Show details", systemImage: Icons.details) }
        if model.canBlockSender(of: row) {
            Button { model.blockSender(of: row) } label: {
                ModuleLabel("Block sender", systemImage: Icons.blockSender)
            }
        }
    }

    /// The bar's More: for the conversation (Reply all and Forward are behind Reply, Flag is on the bar).
    @ViewBuilder private var moreMenu: some View {
        if let latest = model.latest {
            Button { markUnread() } label: { ModuleLabel("Mark unread", systemImage: Icons.unread) }
            Button { isMoving = true } label: { ModuleLabel("Move", systemImage: Icons.move) }
            if model.isInJunk {
                Button { model.notJunk() } label: {
                    ModuleLabel("Not junk", systemImage: Icons.folder(MailFolderKind.inbox))
                }
            } else {
                Menu {
                    Button { model.report(.junk) } label: { ModuleLabel("Junk", systemImage: Icons.junk) }
                    Button { model.report(.phishing) } label: {
                        ModuleLabel("Phishing", systemImage: Icons.phishing)
                    }
                } label: {
                    ModuleLabel("Report junk", systemImage: Icons.junk)
                }
                if model.canBlockSender {
                    Button { model.blockSender() } label: {
                        ModuleLabel("Block sender", systemImage: Icons.blockSender)
                    }
                }
            }
            if latest.focus != .other {
                Button { model.setInboxClass(.other) } label: {
                    ModuleLabel("Move to Other", systemImage: Icons.moveToOther)
                }
            } else {
                Button { model.setInboxClass(.focused) } label: {
                    ModuleLabel("Move to Focused", systemImage: Icons.moveToFocused)
                }
            }
            Button { details = latest } label: { ModuleLabel("Show details", systemImage: Icons.details) }
        }
    }
}

/// A link waiting for the owner's say-so.
struct LinkTarget: Identifiable {
    let url: URL
    /// The link is in a message marked phishing.
    var phishing = false
    let id = UUID()
}

extension MessageView {
    /// The conversation shown: `model` is made as the view is drawn first, never by a redraw.
    init(
        app: AppModel, model: @autoclosure @escaping () -> ThreadModel, isListHidden: Binding<Bool>? = nil,
        onGone: @escaping () -> Void = {}, follows: String? = nil, shows: MessageChoice? = nil, ownWindow: Bool = false,
        inMacPane: Bool = false, publishesCommands: Bool = true
    ) {
        self.app = app
        makeModel = model
        self.isListHidden = isListHidden
        self.onGone = onGone
        self.follows = follows
        self.shows = shows
        self.ownWindow = ownWindow
        self.inMacPane = inMacPane
        self.publishesCommands = publishesCommands
    }

    /// The conversation's model, the same while the view is.
    var model: ThreadModel { madeModel(makeModel) }

    private var subject: String {
        model.subject.isEmpty ? String(localized: "(No subject)", bundle: .module) : model.subject
    }

    /// The menu bar's mail commands on this conversation, the same through a redraw.
    private var menuCommands: MailCommandTarget? {
        guard publishesCommands else { return nil }
        let actions = MailActions(selection: selection)
        return MailCommandTarget(actions: actions, owner: model, perform: perform)
    }
}

extension MessageView {
    /// The subject held still over the messages. One open message has its header held under it too,
    /// and its body scrolls; several scroll under the subject, each with its header. The messages are
    /// the same rows of the same scroll view either way, so a reply joining leaves the message being
    /// read where it was.
    private var pinned: some View {
        let held = model.items.count == 1 ? model.items.first.flatMap { $0.isExpanded ? $0 : nil } : nil
        return HeldLayout {
            subjectTitle
            if let held {
                // A header taller than half the place (many recipients, the details open) scrolls
                // itself, so the body keeps room to be read; the layout gives it its height in one pass.
                ScrollView { measuredHeader(held) }
                    .scrollBounceBehavior(.basedOnSize)
                // A line, not a `Divider`, which takes its direction from a stack.
                Rectangle().fill(Theme.separator).frame(height: 1)
            }
            ScrollViewReader { reader in
                ScrollView {
                    // Not lazy: on the Mac a lazy stack guesses the height of rows out of sight and changes
                    // it while scrolling, which threw the wheel back to the top. A conversation is a few rows.
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.items) { item in
                            itemView(item, part: held == nil ? .whole : .body)
                                .id(item.id)
                            if held == nil { Divider().padding(.leading, 16) }
                        }
                    }
                    .padding(.bottom, bottomRoom)
                    .paneKeysTarget(paneKeys)
                }
                // A message chosen under the conversation's row: the pane goes to it.
                .onChange(of: model.showings) { _, _ in
                    guard let message = model.shownMessage else { return }
                    withAnimation(.snappy) { reader.scrollTo(message, anchor: .top) }
                }
            }
        }
        .paneKeysRegion(paneKeys)
        .onChange(of: held?.id) { before, now in
            // A held header cut to half the place moves whole into the messages when a reply joins:
            // the pane moves down by what was cut, so the body stays where it was on screen.
            guard let before, now == nil, let height = heldHeaderHeights[before], pinnedHeight > 0 else { return }
            paneKeys.move(by: max(height - pinnedHeight / 2, 0))
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { pinnedHeight = $0 })
    }
}
