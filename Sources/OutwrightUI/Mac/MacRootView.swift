// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
public import SwiftUI
import OutwrightClient

/// The Mac's main window: a sidebar of the chosen section's tree, a content column (the message
/// list, the calendar, the contact list) and a detail pane, in the system's split view. The window's
/// title says what is shown. It replaces the shared `RootView` on the Mac: no tab rail, no size
/// classes, no drawer.
public struct MacRootView: View {
    @Bindable var app: AppModel
    /// The Inbox showed its mail once: the contacts are read from then on.
    @State private var inboxShown = false
    @State private var inbox: InboxModel
    @State private var drawer: DrawerModel
    @State private var calendar: CalendarModel
    @State private var contacts: ContactsModel
    @State private var navigation: MacNavigation
    @State private var mail: MacMailSelection
    @State private var mailCommandsOfList: MacMailCommands
    @State private var search: MacSearch
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var conversations: MacConversations
    @State private var todayCalendar: CalendarModel

    public init(app: AppModel) {
        self.app = app
        let screens = app.screens { MacRootScreens(app: app) }
        _inbox = State(initialValue: screens.inbox)
        _drawer = State(initialValue: screens.drawer)
        _calendar = State(initialValue: screens.calendar)
        _contacts = State(initialValue: screens.contacts)
        _navigation = State(initialValue: screens.navigation)
        _search = State(initialValue: screens.search)
        _mail = State(initialValue: screens.mail)
        _mailCommandsOfList = State(initialValue: screens.mailCommandsOfList)
        _conversations = State(initialValue: screens.conversations)
        _todayCalendar = State(initialValue: screens.todayCalendar)
    }

    /// The window reads nothing that changes here: each part (the sidebar, the section in view, the
    /// list, the reading pane, the title and the toolbar) reads its own, so a change draws that part
    /// again and never the whole window.
    public var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            MacSidebar(
                navigation: navigation, app: app, drawer: drawer, calendar: calendar, contacts: contacts,
                commands: mailCommandsOfList)
        } detail: {
            MacSectionDetail(
                app: app, navigation: navigation, search: search, inbox: inbox, mail: mail,
                commands: mailCommandsOfList, conversations: conversations, calendar: calendar, contacts: contacts,
                todayCalendar: todayCalendar)
        }
        .modifier(MacWindowChrome(
            app: app, navigation: navigation, search: search, inbox: inbox, commands: mailCommandsOfList,
            calendar: calendar, contacts: contacts))
        .modifier(MacRootFollowing(app: app, navigation: navigation, search: search, inbox: inbox, mail: mail))
        .modifier(MacRootPresentations(app: app, navigation: navigation))
        .sheetRoom()
        .environment(app)
        // The calendar and the contacts read as the app starts, kept current after: their sections
        // open on what they hold, the first time too.
        // Read once the Inbox has shown its mail, so it never competes with the first screen.
        .onChange(of: inbox.sections.isEmpty, initial: true) { _, empty in if !empty { inboxShown = true } }
        .task(id: inboxShown) { if inboxShown { await contacts.observe() } }
        .onChange(of: app.calendarReads, initial: true) { _, reads in
            if reads.ready { calendar.reload() }
        }
        // A perf run driven from inside (perf builds launched with --perf-drive only).
        .task { await PerfDriver.run(app: app, inbox: inbox) }
    }
}

/// What the window's title bar shows and does: the title, the unread count under it, the toolbar of
/// the section in view and the search field. Read here, so a new count, the list's selection or the
/// search draws the title bar again and nothing under it.
struct MacWindowChrome: ViewModifier {
    let app: AppModel
    let navigation: MacNavigation
    @Bindable var search: MacSearch
    let inbox: InboxModel
    let commands: MacMailCommands
    let calendar: CalendarModel
    let contacts: ContactsModel
    @FocusState private var searchFocused: Bool
    /// The Today pane stands beside the mail.
    @AppStorage(SettingsKeys.macTodayPane) private var showsToday = true
    /// The window is wide enough for the toolbar's names beside its pictures.
    @State private var isWide = true

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Bool.self, of: { $0.size.width >= MacRootView.wideWidth }, action: { isWide = $0 })
            .navigationTitle(Text(verbatim: navigation.title.name))
            .navigationSubtitle(subtitle)
            .toolbar {
                MacToolbar(
                    app: app, section: navigation.section,
                    mail: search.showsResults ? search.resultCommands : commands.target, inbox: inbox,
                    calendar: calendar, contacts: contacts, labelled: isWide, showsToday: $showsToday)
            }
            .searchable(text: $search.text, placement: .toolbar, prompt: Text(ui: searchPrompt))
            .searchFocused($searchFocused)
            .onSubmit(of: .search) { search.submit() }
            // Escape leaves the search, wherever the focus is; the list's selection stays.
            .onExitCommand {
                let state = MacKeyState(rows: [], selection: [], searching: search.showsResults)
                if MacKeyboard.handle(.escape, in: state) == .leaveSearch { search.leave() }
            }
            // Find (⌘F) in the menu bar puts the focus in the field.
            .focusedSceneValue(\.macFind, MacFind { searchFocused = true })
            // ⌘F pressed in a message's own window.
            .onChange(of: app.searchWaits, initial: true) { _, waits in
                guard waits else { return }
                app.searchWaits = false
                searchFocused = true
            }
            // The commands of a search result's conversation, read only while the results show: the
            // focus moving elsewhere (a sheet, another window) never makes the toolbar again.
            .background { if search.showsResults { MacResultCommands(search: search) } }
    }

    /// What the search field searches here.
    private var searchPrompt: LocalizedStringKey {
        switch navigation.section {
        case .mail: "Mail, people, files"
        case .calendar: "Search events"
        case .contacts: "Search contacts"
        }
    }

    /// The unread count under the title, none when nothing is unread.
    private var subtitle: Text {
        let unread = navigation.title.unread
        return unread > 0 ? Text(ui: "\(unread) unread") : Text(verbatim: "")
    }
}

/// Reads the mail commands of the conversation in front (a search result's, as it gives them to the
/// menu bar) into the search, for the toolbar.
private struct MacResultCommands: View {
    let search: MacSearch
    @FocusedValue(\.mailCommands) private var commands

    var body: some View {
        Color.clear
            .onChange(of: commands, initial: true) { _, now in search.resultCommands = now }
            .onDisappear { search.resultCommands = nil }
    }
}

/// What the window follows apart from what it shows: the section's search, Undo in the Edit menu, an
/// event's details closed, the folder chosen, Settings and messages asked for elsewhere, and the
/// app in front or not.
struct MacRootFollowing: ViewModifier {
    let app: AppModel
    let navigation: MacNavigation
    let search: MacSearch
    let inbox: InboxModel
    let mail: MacMailSelection
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openSettings) private var openSettings
    @Environment(\.undoManager) private var undoManager

    func body(content: Content) -> some View {
        content
            .onChange(of: navigation.section) { _, section in search.sectionChanged(to: section) }
            // Edit › Undo (⌘Z) takes back the move or delete waiting out its undo window, as Undo in its
            // bar does: here, where it is followed whatever the window shows.
            .onChange(of: app.pendingMail.current?.id, initial: true) { _, _ in
                app.pendingMail.followUndo(on: undoManager)
            }
            // The event's details closed in the pane (or gone to its editor, or to a person's card): what
            // waited for them opens.
            .onChange(of: app.eventToShow) { _, shown in if shown == nil { app.openPending() } }
            // Here, not in the list's column, which is not there while search shows its results: another
            // folder never keeps the old one's choice.
            .onChange(of: app.scope) { _, scope in
                inbox.scope = scope
                mail.rows = []
            }
            // Settings asked for in the window (an account's banner, its menu in the sidebar): its own window.
            .onChange(of: app.settingsWindowRequests) { _, _ in openSettings() }
            // A message opened from elsewhere (a person's card, search) opens in a window of its own.
            .onChange(of: app.messageToOpen, initial: true) { _, message in
                guard let message else { return }
                app.messageToOpen = nil
                app.openMessageWindow(message)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    app.usage.foreground(true)
                    // A spare whose process the system ended while the app was away is made again.
                    SpareWebViews.shared.warmUp()
                }
                if phase == .background { app.usage.foreground(false) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                app.usage.cameToFront()
            }
    }
}

extension MacRootView {
    /// The width from which the toolbar's mail commands carry their names, as a desktop mail app's do.
    nonisolated static let wideWidth: CGFloat = 1_100
}

/// The detail pane with nothing chosen.
struct MacEmptyDetail: View {
    let text: LocalizedStringKey
    let icon: String

    var body: some View {
        ContentUnavailableView {
            Label { Text(ui: text) } icon: { Image(systemName: icon) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What the main window presents over itself, as the shared root does on the phone: the first run's
/// Add account, a person, an event, an editor, help, a setup. On the Mac compose and messages are
/// windows of their own, never sheets here.
struct MacRootPresentations: ViewModifier {
    @Bindable var app: AppModel
    let navigation: MacNavigation

    func body(content: Content) -> some View {
        content
            .onAppear {
                app.appeared()
                app.usage.rootShown()
                // A message's body and the editor then show at once, not after WebKit has started a process.
                ReadingRuleLists.warmUp()
            }
            .sheet(isPresented: Binding(get: { app.usage.canPresentConsent }, set: { shown in
                if !shown { app.usage.consentDismissed() }
            }), onDismiss: { app.usage.consentDismissed() }, content: {
                app.modules.usagePresentation?.consentPage().sheetSize(.card)
            })
            .whatsNewSheet(app)
            .signInFailureAlert(app)
            .modifier(MacRootSheets(app: app, navigation: navigation))
    }
}

/// The sheets of the main window the model opens.
struct MacRootSheets: ViewModifier {
    @Bindable var app: AppModel
    let navigation: MacNavigation

    func body(content: Content) -> some View {
        content
            // In the calendar an event's details stand in its detail pane; elsewhere they are a sheet.
            .sheet(
                item: Binding(get: { navigation.eventSheet }, set: { app.eventToShow = $0 }),
                onDismiss: { app.openPending() },
                content: { EventDetailsView(app: app, request: $0).sheetSize(.card) })
            .sheet(
                item: $app.eventEditor, onDismiss: { app.openPending() },
                content: { EventEditorView(app: app, request: $0).sheetSize(.form) })
            .sheet(
                item: $app.personToShow, onDismiss: { app.openPending() },
                content: { PersonCardView(app: app, request: $0, presentation: .sheet).sheetSize(.card) })
            .sheet(
                item: $app.contactEditor, onDismiss: { app.openPending() },
                content: { ContactEditorView(app: app, request: $0).sheetSize(.form) })
            .firstRunRestoreCover(app)
            .sheet(
                isPresented: $app.isAddingAccount, onDismiss: { app.openPending() },
                content: {
                    AddAccountSheet(app: app, placement: app.addingFirstAccount ? .firstRun : .sheet).sheetSize(.form)
                })
            .sheet(
                isPresented: $app.isShowingHelp, onDismiss: { app.openPending() },
                content: { HelpView(mac: true).sheetSize(.card) })
            .sheet(
                item: Bindable(app.setup).setupFileToOpen, onDismiss: { app.setup.setupFileClosed() },
                content: { RestoreSetupView(app: app, url: $0.url).sheetSize(.form) })
            .sheet(
                isPresented: Bindable(app.setup).isBringingSetup, onDismiss: { app.openPending() },
                content: { NavigationStack { ReceiveSetupView(app: app, cancellable: true) }.sheetSize(.form) })
            .onOpenURL { url in
                if url.isFileURL { app.setup.openSetupFile(url) }
            }
    }
}

/// The Mac window's models, made once for the app as `RootScreens` are.
@MainActor
final class MacRootScreens {
    let inbox: InboxModel
    let drawer: DrawerModel
    let calendar: CalendarModel
    let contacts: ContactsModel
    let navigation: MacNavigation
    let search: MacSearch
    let mail: MacMailSelection
    let mailCommandsOfList: MacMailCommands
    let conversations: MacConversations
    let todayCalendar: CalendarModel

    init(app: AppModel) {
        inbox = InboxModel(
            app: app, scope: app.scope, refresher: { await app.pullRefresh() }, pending: app.pendingMail)
        // Every account's folders stand in the sidebar: the drawer's model on all accounts.
        drawer = DrawerModel(app: app, selected: nil, pending: app.pendingMail)
        calendar = CalendarModel(app: app)
        contacts = ContactsModel(app: app)
        navigation = MacNavigation(app: app, drawer: drawer, calendar: calendar, contacts: contacts)
        search = MacSearch(app: app, contacts: contacts)
        mail = MacMailSelection()
        mailCommandsOfList = MacMailCommands(app: app, inbox: inbox, selection: mail)
        conversations = MacConversations(app: app, selection: mail)
        todayCalendar = CalendarModel.todayPane(app: app)
        // The Mac's window has the room for the weeks.
        calendar.isRegularWidth = true
    }
}
#endif
