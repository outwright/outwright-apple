// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import SwiftUI
import OutwrightClient

/// The app: tabs, the mail stack, and the drawer over everything.
public struct RootView: View {
    @Bindable var app: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var inbox: InboxModel
    @State private var drawer: DrawerModel
    @State private var calendar: CalendarModel
    @State private var contacts: ContactsModel
    /// The Inbox showed its mail once: the contacts are read from then on.
    @State private var inboxShown = false
    @State private var path: [String] = []
    /// Which columns of a wide tab show.
    @State private var sidebarState = SidebarState()
    /// The window's width, which decides whether the sidebar stands beside the list.
    @State private var splitWidth: CGFloat = 0
    /// The mail list is on screen (or coming back, as a swipe back begins): the tabs show with it.
    @State private var listInView = true
    /// The mail tab has just come back: the list appearing now does so under what is pushed, not as a swipe.
    @State private var mailTabReturning = false
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The compose request open, and whether it opened as a sheet.
    @State private var composeOnSheet: (id: ComposeRequest.ID, sheet: Bool)?

    public init(app: AppModel) {
        self.app = app
        let screens = app.screens { RootScreens(app: app) }
        _inbox = State(initialValue: screens.inbox)
        _drawer = State(initialValue: screens.drawer)
        _calendar = State(initialValue: screens.calendar)
        _contacts = State(initialValue: screens.contacts)
    }

    @Environment(\.verticalSizeClass) private var heightClass

    /// The layout the window's room gives.
    private var layout: WideLayout { WideLayout.of(width: widthClass, height: heightClass) }

    /// Wide enough for the list and the conversation side by side.
    private var isWide: Bool { layout.isWide }

    /// On a phone, a message or a contact's card pushed over its list has the screen, without the tabs.
    private var hidesTabs: Bool {
        guard !isWide else { return false }
        switch app.selectedTab {
        case .mail: return PushedList.covers(path: path, listInView: listInView)
        case .contacts: return PushedList.covers(path: contacts.path, listInView: contacts.isListInView)
        case .calendar: return false
        }
    }

    /// The compose request, for the sheet (`onSheet`) or for the full-screen cover.
    private func composeRequest(onSheet: Bool) -> Binding<ComposeRequest?> {
        Binding {
            guard let request = app.composeRequest else { return nil }
            let sheet = composeOnSheet.flatMap { $0.id == request.id ? $0.sheet : nil } ?? isWide
            return sheet == onSheet ? request : nil
        } set: { request in
            app.composeRequest = request
        }
    }

    public var body: some View {
        ZStack(alignment: .leading) {
            TabBar(
                app: app, contacts: contacts, calendar: calendar,
                hidesTabs: hidesTabs,
                wide: WideContext(layout: layout, state: $sidebarState, width: $splitWidth, drawer: drawer)
            ) {
                if isWide {
                    MailSplit(
                        app: app, inbox: inbox, drawer: drawer, calendar: calendar, contacts: contacts,
                        layout: layout, state: $sidebarState, width: $splitWidth)
                } else {
                    NavigationStack(path: $path) {
                        InboxView(app: app, model: inbox, path: $path)
                            // The list appears as a swipe back begins and disappears again if it is
                            // given up, so the tabs come and go with the gesture, not after it.
                            .onAppear {
                                listInView = PushedList.inViewOnAppear(path: path, tabReturning: mailTabReturning)
                                mailTabReturning = false
                            }
                            .onDisappear { listInView = false }
                            .navigationDestination(for: String.self) { id in
                                MessageView(app: app, model: ThreadModel(app: app, message: id, seed: inbox.row(id)))
                            }
                    }
                }
            }
            // Where the sidebar stands, it holds what the drawer would.
            if app.isDrawerOpen, layout != .sidebar {
                Theme.scrim
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation(.snappy) { app.isDrawerOpen = false } }
                    .transition(.opacity)
                GeometryReader { geometry in
                    DrawerView(app: app, model: drawer, calendar: calendar, contacts: contacts)
                        // At the accessibility sizes the folders' names need nearly the whole width.
                        .frame(width: min(geometry.size.width * (dynamicTypeSize.isAccessibilitySize ? 0.92 : 0.84),
                            380))
                }
                .transition(.move(edge: .leading))
            }
        }
        .onAppear {
            app.appeared()
            app.usage.rootShown()
            // The owner's yes to the question the first reminder asks hands the reminders over again.
            let push = app.push
            SystemNoticeCenter.permission.whenGranted { Task { @MainActor in push.notificationsGranted() } }
            // A message's body and the editor then show at once, not after WebKit has started.
            ReadingRuleLists.warmUp()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                app.usage.foreground(true)
                app.push.cameToFront()
                // A spare whose process the system ended while the app was away is made again.
                SpareWebViews.shared.warmUp()
            }
            if phase == .background { app.usage.foreground(false) }
        }
        .sheet(isPresented: Binding(get: { app.usage.canPresentConsent }, set: { shown in
            if !shown { app.usage.consentDismissed() }
        }), onDismiss: { app.usage.consentDismissed() }, content: {
            app.modules.usagePresentation?.consentPage().sheetSize(.card)
        })
        .whatsNewSheet(app)
        .signInFailureAlert(app)
        .onChange(of: app.isDrawerOpen, initial: true) { _, open in
            if open {
                drawer.selected = app.engineAccountInView?.id
                    ?? (app.engineAccounts.count == 1 ? app.engineAccounts.first?.id : nil)
                Task { await drawer.refresh() }
                if case .folder(let current) = app.scope {
                    drawer.reveal(current)
                }
            } else {
                app.drawerClosed()
            }
        }
        // The calendar and the contacts read as the app starts, kept current after: their tabs open
        // on what they hold, the first time too.
        // Read once the Inbox has shown its mail, so it never competes with the first screen.
        .onChange(of: inbox.sections.isEmpty, initial: true) { _, empty in if !empty { inboxShown = true } }
        .task(id: inboxShown) { if inboxShown { await contacts.observe() } }
        // A perf run driven from inside (perf builds launched with --perf-drive only).
        .task { await PerfDriver.run(app: app, inbox: inbox) }
        .onChange(of: app.calendarReads, initial: true) { _, reads in
            if reads.ready { calendar.reload() }
        }
        .onChange(of: app.scope) { _, _ in path = [] }
        // A message pushed: the tabs go as it slides in.
        .onChange(of: path) { _, now in if !now.isEmpty { listInView = false } }
        // Back on a tab its list may appear under what is pushed over it: the tabs follow what is pushed.
        // Whichever comes first, the list's appearing or this, the tabs stay off what is pushed; the
        // mark lasts until the list has appeared, or to the next turn when it does not.
        .onChange(of: app.selectedTab) { _, _ in
            listInView = path.isEmpty
            contacts.isListInView = contacts.path.isEmpty
            mailTabReturning = true
            contacts.isTabReturning = true
            Task { @MainActor in
                mailTabReturning = false
                contacts.isTabReturning = false
            }
        }
        .onChange(of: app.messageToOpen, initial: true) { _, message in
            guard let message else { return }
            app.messageToOpen = nil
            if isWide { inbox.selected = message } else { path = [message] }
        }
        // A turn between one column and two keeps the open conversation open.
        // Not at launch: the path and the selection are empty then, and a message opened at launch is kept.
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { splitWidth = $0 }
        .environment(\.wideLayout, layout)
        // The drawer is read as it opens; the iPad's sidebars stay on screen and follow the engine's
        // broadcasts.
        .onChange(of: layout, initial: true) { _, now in app.searchInColumns = now == .sidebar }
        .onChange(of: layout) { _, now in
            sidebarState.layoutChanged()
            if now == .sidebar, app.isDrawerOpen { app.isDrawerOpen = false }
        }
        .onChange(of: app.sidebarToggles) { _, _ in
            withAnimation(.snappy) {
                sidebarState.toggle(layout, width: splitWidth, twoColumns: app.selectedTab == .calendar)
            }
        }
        .onChange(of: isWide) { _, wide in
            let carried = PaneSelection.carry(path: path, selected: inbox.selected, wide: wide)
            path = carried.path
            inbox.selected = carried.selected
        }
        .sheet(
            item: $app.eventToShow, onDismiss: { app.openPending() },
            content: { EventDetailsView(app: app, request: $0).sheetSize(.card) })
        .sheet(
            item: $app.eventEditor, onDismiss: { app.openPending() },
            content: { EventEditorView(app: app, request: $0).sheetSize(.form) })
        // Compose has the whole screen on a phone and is a sheet on a wide screen, chosen as it opens:
        // turning the phone while writing never swaps (and so closes) it.
        .sheet(item: composeRequest(onSheet: true), onDismiss: { app.openPending() },
            content: { ComposeSheet(app: app, request: $0).sheetSize(.form) })
        .screenCover(item: composeRequest(onSheet: false), onDismiss: { app.openPending() },
            content: { ComposeSheet(app: app, request: $0).sheetSize(.form) })
        .onChange(of: app.composeRequest?.id, initial: true) { _, id in
            composeOnSheet = id.map { ($0, isWide) }
        }
        .sheet(
            item: $app.personToShow, onDismiss: { app.openPending() },
            content: { PersonCardView(app: app, request: $0, presentation: .sheet).sheetSize(.card) })
        .sheet(
            item: $app.contactEditor, onDismiss: { app.openPending() },
            content: { ContactEditorView(app: app, request: $0).sheetSize(.form) })
        .screenCover(
            // The cover goes when search moves into the columns; that does not close search.
            isPresented: Binding { app.isSearching && !app.searchInColumns } set: { shown in
                if !app.searchInColumns { app.isSearching = shown }
            },
            onDismiss: { app.openPending() },
            content: {
                if let search = app.search { SearchView(app: app, model: search).sheetSize(.form) }
            })
        .sheet(
            isPresented: Binding(
                get: { app.isAddingAccount && !app.addingFirstAccount }, set: { app.isAddingAccount = $0 }),
            onDismiss: { app.openPending() },
            content: { AddAccountSheet(app: app, placement: .sheet).sheetSize(.form) })
        // An upgrade onto the new engine says so once, over everything, with OK.
        .screenCover(
            isPresented: Binding(get: { app.handover.screen != nil }, set: { if !$0 { app.handover.seen() } }),
            content: { MovingToNewEngineView(app: app).sheetSize(.card) })
        // The setup brought back at the first run, before any Add account.
        .firstRunRestoreCover(app)
        // The first account is added on a screen of its own that cannot be cancelled.
        .screenCover(
            isPresented: Binding(
                get: { app.isAddingAccount && app.addingFirstAccount }, set: { app.isAddingAccount = $0 }),
            onDismiss: { app.openPending() },
            content: { AddAccountSheet(app: app, placement: .firstRun).sheetSize(.form) })
        .sheet(isPresented: $app.isShowingSettings) {
            app.openPending()
        } content: {
            // A switch to the server's sign-in from an account's settings fails while they are open.
            SettingsView(app: app).sheetSize(.form).signInFailureAlert(app)
        }
        .sheet(
            isPresented: $app.isShowingHelp, onDismiss: { app.openPending() },
            content: {
                // Half height is a phone's way; an iPad's form sheet shows it whole.
                HelpView(mac: app.capabilities.windows)
                    .presentationDetents(layout == .sidebar ? [.large] : [.medium, .large]).sheetSize(.card)
            })
        .sheet(
            item: Bindable(app.setup).setupFileToOpen, onDismiss: { app.setup.setupFileClosed() },
            content: { RestoreSetupView(app: app, url: $0.url).sheetSize(.form) })
        .sheet(
            isPresented: Bindable(app.setup).isBringingSetup, onDismiss: { app.openPending() },
            content: { NavigationStack { ReceiveSetupView(app: app, cancellable: true) }.sheetSize(.form) })
        // Below every sheet: one attached after it does not get the app. Modules' rows in Settings open
        // the app's screens with it, and screens' own sheets close through it when a tapped reminder
        // needs the room (`closesForEvents`).
        .environment(app)
        // A setup file opened from AirDrop, Files or a mail; a mailto link another app opened.
        .onOpenURL { url in
            if url.isFileURL {
                app.setup.openSetupFile(url)
            } else if url.scheme?.lowercased() == "mailto" {
                app.compose(.mailto(url.absoluteString))
            }
        }
    }
}

/// A short guide until there is a help site.
struct HelpView: View {
    /// On the Mac the list is used with the pointer and the keyboard, not by swipes and touch.
    var mac = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKeys.swipeLeading) private var swipeRight = SwipeAction.leadingDefault.rawValue
    @AppStorage(SettingsKeys.swipeTrailing) private var swipeLeft = SwipeAction.trailingDefault.rawValue

    var body: some View {
        NavigationStack {
            List {
                if mac {
                    ModuleLabel(
                        "Press Delete to delete the chosen message, or drag it onto a folder to move it.",
                        systemImage: Icons.delete)
                    ModuleLabel("Click a message with ⌘ or ⇧ held to select several.", systemImage: Icons.rowSelected)
                } else {
                    swipeLine(SwipeAction(rawValue: swipeLeft) ?? .trailingDefault, edge: .trailing)
                    swipeLine(SwipeAction(rawValue: swipeRight) ?? .leadingDefault, edge: .leading)
                    ModuleLabel("Touch and hold a message to select several.", systemImage: Icons.rowSelected)
                }
                ModuleLabel(
                    "Focused holds mail from people; Other holds newsletters and the like.", systemImage: Icons.focused)
                ModuleLabel("Pictures on the web are only downloaded when you ask.", systemImage: Icons.picture)
            }
            .navigationTitle(Text(ui: "Help"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text(ui: "Done") }
                }
            }
        }
    }
}

extension HelpView {
    /// What a swipe does, as Settings chose it; nothing for None.
    @ViewBuilder func swipeLine(_ action: SwipeAction, edge: SwipeEdge) -> some View {
        if action != .none {
            let format = edge == .trailing
                ? L10n.string("Swipe left on a message to %@.") : L10n.string("Swipe right on a message to %@.")
            Label {
                Text(verbatim: String(format: format, action.helpPhrase))
            } icon: {
                Image(systemName: action.icon)
            }
        }
    }
}
