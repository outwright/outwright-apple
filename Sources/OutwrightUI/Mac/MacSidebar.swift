// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import OutwrightClient
import SwiftUI

/// The Mac window's sidebar: the chosen section's own tree (Mail's favourites and each account's
/// folders with their unread counts, Calendar's calendars, Contacts' address books), and the three
/// sections at its foot, as Outlook for Mac has them.
struct MacSidebar: View {
    @Bindable var navigation: MacNavigation
    let app: AppModel
    let drawer: DrawerModel
    let calendar: CalendarModel
    let contacts: ContactsModel
    /// What messages dropped on a folder do: moved there, or refused. An object, not a closure, so
    /// the sidebar is the same view while nothing it shows changed.
    let commands: MacMailCommands

    var body: some View {
        Group {
            switch navigation.section {
            case .mail: MacMailSidebar(navigation: navigation, app: app, drawer: drawer, commands: commands)
            case .calendar: MacCalendarSidebar(navigation: navigation, app: app, calendar: calendar)
            case .contacts: MacBookSidebar(navigation: navigation, contacts: contacts)
            }
        }
        .listStyle(.sidebar)
        .safeAreaBar(edge: .bottom, spacing: 0) { MacSidebarFoot(navigation: navigation, app: app) }
        .navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 360)
    }
}

/// The foot of the sidebar: what the engine is doing, over the three sections. Its own view, so the
/// work coming and going draws nothing else of the sidebar again.
private struct MacSidebarFoot: View {
    let navigation: MacNavigation
    let app: AppModel

    var body: some View {
        VStack(spacing: 0) {
            MacWorkStatus(app: app)
            sections
        }
        .animation(.easeInOut(duration: 0.3), value: app.workStatus.shown == nil)
    }

    // MARK: Sections

    /// Mail, Calendar and Contacts, one chosen at a time.
    private var sections: some View {
        // Without animation: the other section shows at once, never as an animated change of the window.
        Picker(selection: Binding(get: { navigation.section }, set: { section in
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { navigation.select(section: section) }
        })) {
            ForEach(app.sections, id: \.self) { tab in
                Image(systemName: Self.icon(tab))
                    .accessibilityLabel(Text(ui: Self.name(tab)))
                    .help(Text(ui: Self.name(tab)))
                    .tag(tab)
            }
        } label: {
            Text(ui: "Section")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)
        .padding(10)
        .accessibilityIdentifier("mac.sections")
    }

    static func icon(_ tab: Tab) -> String {
        switch tab {
        case .mail: Icons.mail
        case .calendar: Icons.calendar
        case .contacts: Icons.contacts
        }
    }

    static func name(_ tab: Tab) -> LocalizedStringKey {
        switch tab {
        case .mail: "Mail"
        case .calendar: "Calendar"
        case .contacts: "Contacts"
        }
    }
}

/// Mail's part of the sidebar: every inbox and the favourites, then each account's folders as a
/// tree, each with its unread count; a folder's right-click menu changes it.
struct MacMailSidebar: View {
    @Bindable var navigation: MacNavigation
    let app: AppModel
    @Bindable var drawer: DrawerModel
    let commands: MacMailCommands
    @State var folderSheet: FolderSheet?
    @State var deleting: (folder: MailFolder, warning: DeleteWarning)?
    @State var folderProblem: String?
    @AppStorage(SettingsKeys.macSidebarFolded) private var folded = ""

    var body: some View {
        list
            .sheet(item: $folderSheet) { folderSheetView($0).sheetSize(.card) }
            .closesForEvents(isOpen: folderSheet != nil) { folderSheet = nil }
            .closesForQuit($folderSheet)
            .closesForQuit($folderProblem)
            .alert(
                Text(ui: "The folder couldn't be changed."),
                isPresented: Binding(
                    get: { folderProblem != nil || drawer.problem != nil },
                    set: { if !$0 { folderProblem = nil; drawer.problem = nil } }),
                presenting: folderProblem ?? drawer.problem
            ) { _ in
                Button { folderProblem = nil; drawer.problem = nil } label: { Text(ui: "OK") }
            } message: { problem in
                Text(problem)
            }
            .closesForQuit($deleting)
            .confirmationDialog(
                Text(ui: "Delete folder?"),
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible, presenting: deleting
            ) { chosen in
                Button(role: .destructive) {
                    let folder = chosen.folder
                    Task {
                        folderProblem = await app.deleteFolder(folder)
                        drawer.reload()
                    }
                } label: {
                    Text(ui: "Delete")
                }
            } message: { chosen in
                Text(chosen.warning.message(FolderNames.name(chosen.folder)))
            }
    }

    /// A section of the sidebar open or folded, as kept across launches.
    private func expanded(_ section: String) -> Binding<Bool> {
        Binding(
            get: { MacSidebarSections(stored: folded).isExpanded(section) },
            set: { isExpanded in
                var sections = MacSidebarSections(stored: folded)
                sections.setExpanded(section, isExpanded)
                folded = sections.stored
            })
    }

    private var list: some View {
        ScrollViewReader { reader in
            folders
                // The folder in view is always seen: its section opens and the list goes to it, also
                // when it was chosen elsewhere (a notification, search, a folder that went).
                .onChange(of: navigation.sidebarSelection, initial: true) { _, chosen in
                    guard let chosen else { return }
                    if let opened = MacSidebarSections.showing(navigation.sectionInView, stored: folded) {
                        folded = opened
                    }
                    Task { @MainActor in reader.scrollTo(chosen) }
                }
        }
    }

    private var folders: some View {
        List(selection: $navigation.sidebarSelection) {
            let hasInbox = navigation.hasInbox
            if hasInbox || !navigation.favorites.isEmpty {
                Section(isExpanded: expanded(MacSidebarSections.favorites)) {
                    if hasInbox {
                        row(L10n.string("All inboxes"), icon: Icons.allAccounts, count: .inboxes)
                            .tag(MacSidebarItem.allInboxes)
                            .id(MacSidebarItem.allInboxes)
                    }
                    ForEach(navigation.favorites) { folder in
                        row(folder, below: navigation.accountsBelow[folder.id])
                            .tag(MacSidebarItem.favorite(folder.id))
                            .id(MacSidebarItem.favorite(folder.id))
                            .contextMenu { folderMenu(folder) }
                            .dropDestination(for: MessageDrag.self) { drags, _ -> Bool in dropped(drags, on: folder) }
                    }
                } header: {
                    Text(ui: "Favorites")
                }
            }
            ForEach(navigation.mailGroups) { group in
                Section(isExpanded: expanded(group.account.id)) {
                    OutlineGroup(group.folders, children: \.children) { node in
                        row(node.folder)
                            .tag(MacSidebarItem.folder(node.folder.id))
                            .id(MacSidebarItem.folder(node.folder.id))
                            .contextMenu { folderMenu(node.folder) }
                            .dropDestination(for: MessageDrag.self) { drags, _ -> Bool in
                                dropped(drags, on: node.folder)
                            }
                    }
                } header: {
                    accountHeader(group.account)
                }
            }
        }
        .accessibilityIdentifier("mac.folders")
    }

    /// Messages dropped on a folder: each drag moved there as Move does.
    private func dropped(_ drags: [MessageDrag], on folder: MailFolder) -> Bool {
        var moved = false
        for drag in drags where commands.drop(drag, onto: folder) { moved = true }
        return moved
    }

    private func accountHeader(_ account: EngineAccount) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: account.name.isEmpty ? account.address : account.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(Text(verbatim: account.address))
        }
            .contextMenu {
                Button {
                    folderSheet = .create(parent: nil, account: account.id)
                } label: {
                    Label(L10n.string("New folder"), systemImage: Icons.newFolder)
                }
                .disabled(drawer.isWaiting(account.id))
                Button {
                    app.showSettings(account: account.id)
                } label: {
                    Label(L10n.string("Account settings"), systemImage: Icons.settings)
                }
            }
    }

    private func row(_ folder: MailFolder, below: String? = nil) -> some View {
        row(FolderNames.name(folder), icon: Icons.folder(folder.kind), count: .folder(folder), below: below)
    }

    private func row(_ name: String, icon: String, count: MacFolderRow.Count, below: String? = nil) -> some View {
        MacFolderRow(navigation: navigation, name: name, icon: icon, count: count, below: below)
    }
}

/// A folder's row: its icon, its name cut in the middle when long, and its unread count, which it
/// reads itself, so a count that changes draws this row again and nothing else of the sidebar.
struct MacFolderRow: View {
    enum Count: Equatable {
        /// Every account's Inbox together.
        case inboxes
        case folder(MailFolder)
    }

    let navigation: MacNavigation
    let name: String
    let icon: String
    let count: Count
    var below: String?

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                if let below {
                    Text(verbatim: below).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .help(Text(verbatim: name))
        } icon: {
            Image(systemName: icon)
        }
        .badge(unread)
    }

    private var unread: Int {
        switch count {
        case .inboxes: navigation.inboxesUnread
        case .folder(let folder): navigation.unread(folder)
        }
    }
}

/// The foot of the sidebar while the engine works, as Apple Mail has it: one line of what it is
/// doing over a thin bar; clicked, the details. It stays while its popover is open, so the popover
/// keeps its anchor when the work ends and can say that nothing is running now.
private struct MacWorkStatus: View {
    let app: AppModel
    @State private var shown = false
    /// The line last shown, kept while the popover is open after the work ended.
    @State private var last: WorkSummary?

    var body: some View {
        if let summary = app.workStatus.shown ?? (shown ? last : nil) {
            Button { shown = true } label: {
                WorkStatusLabel(summary: summary, font: .caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .transition(.opacity)
            .accessibilityLabel(Text(ui: "What Outwright is doing"))
            .accessibilityValue(Text(verbatim: summary.line))
            .accessibilityIdentifier("work.status")
            .popover(isPresented: $shown, arrowEdge: .trailing) {
                ActivityDetails(app: app, asSheet: false)
            }
            .onChange(of: summary, initial: true) { _, now in last = now }
        }
    }
}
#endif
