// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI
import UniformTypeIdentifiers

/// Settings, grouped as Outlook groups them: the accounts (add, the default one); mail (notifications,
/// signatures, Focused Inbox, the swipes, pictures, sync, background refresh); the calendar (the
/// default one, the subscribed ones); what the build adds; backing up and moving the setup; help;
/// about. Each setting is in one place only.
struct SettingsView: View {
    let app: AppModel
    @AppStorage(SettingsKeys.focusedInbox) private var focusedInbox = true
    @AppStorage(SettingsKeys.backgroundRefresh) private var backgroundRefresh = true
    /// Swipe right is a swipe from the leading edge of a row, swipe left from the trailing one.
    @AppStorage(SettingsKeys.swipeLeading) private var swipeRight = SwipeAction.leadingDefault.rawValue
    @AppStorage(SettingsKeys.swipeTrailing) private var swipeLeft = SwipeAction.trailingDefault.rawValue
    @AppStorage(SettingsKeys.defaultAccount) private var defaultAccount = ""
    @Environment(\.dismiss) private var dismiss
    /// The account shown over the list; settings opened from a sync problem starts at it.
    @State private var path: [String]
    /// The extra address of that account whose page opens over it, until it has.
    @State private var openingAddress: String?
    @State private var helpItem: HelpItemSheet?
    /// Add subscribed calendar is open; how many times it has closed.
    @State private var isAddingSubscription = false
    @State private var subscriptionAddsClosed = 0
    /// Restore from a file: the picker is open, and the file picked.
    @State private var isPickingSetup = false
    @State private var restoringSetup: SetupFileRequest?
    /// Add account is pushed on Settings' own stack, so closing it lands back here.
    @State private var isAddingAccount = false
    /// The calendars new events can go to, as the engine has them.
    @State private var writableCalendars: [CalendarRow] = []
    /// The calendars could not be read, so the default one can't be shown.
    @State private var calendarsFailed = false

    init(app: AppModel) {
        self.app = app
        _path = State(initialValue: app.settingsAccount.map { [$0] } ?? [])
        _openingAddress = State(initialValue: app.settingsAddress)
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(app.engineAccounts) { account in
                        NavigationLink(value: account.id) {
                            HStack(spacing: 12) {
                                Avatar(account: account, size: 36)
                                .attentionDot(!app.attention(for: account.id).isEmpty, ring: Theme.groupedRow)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.name)
                                    Text(account.address)
                                        .font(.subheadline)
                                        .foregroundStyle(Theme.secondaryText)
                                    if app.setup.isUnavailable(account) {
                                        Text(ui: "Not available in this version")
                                            .font(.caption)
                                            .foregroundStyle(Theme.secondaryText)
                                    }
                                }
                            }
                        }
                    }
                    ForEach(app.engineLeaving) { leaving in
                        LeavingAccountRow(leaving, removal: app.settings.removal)
                    }
                    Button {
                        isAddingAccount = true
                    } label: {
                        ModuleLabel("Add account", systemImage: Icons.add)
                    }
                    .accessibilityIdentifier("settings.addAccount")
                    if app.engineAccounts.count > 1 {
                        Picker(selection: defaultAccountSelection) {
                            ForEach(app.engineAccounts) { account in
                                Text(verbatim: account.name).tag(account.id)
                            }
                        } label: {
                            Text(ui: "Default account")
                        }
                        .accessibilityIdentifier("settings.defaultAccount")
                    }
                } header: {
                    Text(ui: "Accounts")
                } footer: {
                    if app.engineAccounts.count > 1 {
                        Text(ui: "New mail is sent from the default account when no account is open.")
                    }
                }
                Section {
                    if !app.engineAccounts.isEmpty {
                        NavigationLink { NotificationsSettingsView(app: app) } label: { Text(ui: "Notifications") }
                            .accessibilityIdentifier("settings.notificationsPage")
                        NavigationLink {
                            SignatureSettings(app: app)
                                .navigationTitle(Text(ui: "Signature"))
                                .inlineNavigationTitle()
                        } label: {
                            Text(ui: "Signature")
                        }
                            .accessibilityIdentifier("settings.signature")
                    }
                    Toggle(isOn: $focusedInbox) { Text(ui: "Focused Inbox") }
                        .accessibilityIdentifier("settings.focusedInbox")
                        .onChange(of: focusedInbox) { app.showBadge() }
                    Picker(selection: $swipeRight) {
                        ForEach(SwipeAction.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                    } label: {
                        Text(ui: "Swipe right")
                    }
                    .accessibilityIdentifier("settings.swipeRight")
                    Picker(selection: $swipeLeft) {
                        ForEach(SwipeAction.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                    } label: {
                        Text(ui: "Swipe left")
                    }
                    .accessibilityIdentifier("settings.swipeLeft")
                    PictureSendersLink(app: app)
                    NavigationLink { MailSyncView(app: app) } label: { Text(ui: "Mail sync") }
                        .accessibilityIdentifier("settings.mailSync")
                } header: {
                    Text(ui: "Mail")
                } footer: {
                    Text(ui: "Focused Inbox sorts mail from people apart from newsletters and the like.")
                }
                // Mail's too, under its own footer.
                Section {
                    Toggle(isOn: $backgroundRefresh) { Text(ui: "Background refresh") }
                        .accessibilityIdentifier("settings.backgroundRefresh")
                } footer: {
                    Text(ui: "Fetches new mail now and then while Outwright is closed. iOS decides when.")
                }
                if calendarsFailed {
                    Section { Text(ui: "The calendar couldn't be read. Try again.").foregroundStyle(Theme.delete) }
                } else if !writableCalendars.isEmpty {
                    DefaultCalendarSection(app: app, calendars: writableCalendars)
                }
                SubscriptionsSection(
                    app: app, isAdding: $isAddingSubscription, addsClosed: subscriptionAddsClosed)
                // What a build adds (Plus) comes after the settings of the app's own.
                ForEach(Array(app.modules.settingsSections.enumerated()), id: \.offset) { _, module in
                    module.section()
                }
                SetupSection(app: app, isPicking: $isPickingSetup)
                helpSection
                Section {
                    LabeledContent {
                        Text(verbatim: Self.version)
                    } label: {
                        Text(ui: "Version")
                    }
                    if let latest = app.usage.whatsNewLatest {
                        NavigationLink {
                            WhatsNewView(screen: latest).navigationTitle(Text(ui: "What's New")).inlineNavigationTitle()
                        } label: { Text(ui: "What's New") }
                            .accessibilityIdentifier("settings.whatsNew")
                    }
                    NavigationLink { LicensesView() } label: { Text(ui: "Licences") }
                        .accessibilityIdentifier("settings.licences")
                    Text(
                        uiNamingDevice: """
                            Open source under the MIT or Apache 2.0 licence. \
                            Your mail stays on this phone and your own servers.
                            """)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                } header: {
                    Text(ui: "About")
                }
            }
            .navigationTitle(Text(ui: "Settings"))
            .inlineNavigationTitle()
            .safeAreaInset(edge: .top, spacing: 0) { NotSavedBanner(app: app) }
            .task(id: app.calendarChanges) {
                let rows = await app.settings.writableCalendars()
                calendarsFailed = rows == nil
                if let rows { writableCalendars = rows }
            }
            .closesForQuit($helpItem)
            .sheet(item: $helpItem) { sheet in
                app.modules.helpItem(id: sheet.id)?.content(app: app) { helpItem = nil }.sheetSize(.form)
            }
            .closesForQuit($isAddingSubscription)
            .sheet(
                isPresented: $isAddingSubscription, onDismiss: { subscriptionAddsClosed &+= 1 },
                content: { SubscriptionAddView(model: SubscriptionAddModel(app: app)).sheetSize(.form) })
            .closesForQuit($isPickingSetup)
            .fileImporter(isPresented: $isPickingSetup, allowedContentTypes: [.outwrightSetup, .data]) { result in
                guard case .success(let url) = result else { return }
                restoringSetup = SetupFileRequest(url: url)
            }
            .closesForQuit($restoringSetup)
            .sheet(item: $restoringSetup) { RestoreSetupView(app: app, url: $0.url).sheetSize(.form) }
            .navigationDestination(isPresented: $isAddingAccount) {
                AddAccountView(app: app, placement: .pushed)
            }
            .navigationDestination(for: String.self) { id in
                if let account = app.engineAccounts.first(where: { $0.id == id }) {
                    AccountSettingsView(app: app, account: account, opening: $openingAddress)
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text(ui: "Done") }
                }
            }
        }
    }

    /// Help, together: the topics, then what the build's modules add (`Modules.helpItems`).
    @ViewBuilder private var helpSection: some View {
        if app.modules.hasHelp || !app.modules.helpItems.isEmpty {
            Section {
                if app.modules.hasHelp {
                    NavigationLink {
                        HelpListView(topics: app.modules.helpTopics)
                    } label: {
                        ModuleLabel("Help", systemImage: Icons.help)
                    }
                    .accessibilityIdentifier("settings.help")
                }
                ForEach(app.modules.helpItems, id: \.id) { item in
                    Button { helpItem = HelpItemSheet(id: item.id) } label: { Text(item.title) }
                        .accessibilityIdentifier(item.id)
                }
            }
        }
    }

    /// The default account as the picker shows it: the first one until another is chosen, or when the
    /// chosen one has been removed.
    private var defaultAccountSelection: Binding<String> {
        Binding {
            app.shownDefaultAccount(defaultAccount)
        } set: {
            defaultAccount = $0
        }
    }

    /// The build's one version, as the engine, the daemon and the command line have it.
    static var version: String { EngineBuild.version }
}

/// The calendar new events go to, among the writable ones; shown once there is one.
struct DefaultCalendarSection: View {
    let app: AppModel
    /// The writable calendars, as the engine has them.
    let calendars: [CalendarRow]
    @State private var chosen: String?
    @State private var failed = false

    var body: some View {
        Section {
            Picker(selection: selection) {
                ForEach(calendars) { cal in
                    Text(verbatim: label(cal, among: calendars)).tag(Optional(cal.id))
                }
            } label: {
                Text(ui: "Default calendar")
            }
            .accessibilityIdentifier("settings.defaultCalendar")
        } header: {
            Text(ui: "Calendar")
        } footer: {
            if failed {
                Text(uiNamingDevice: "The change couldn't be saved on this phone.").foregroundStyle(Theme.delete)
            } else {
                Text(ui: "New events go to this calendar.")
            }
        }
    }

    private var selection: Binding<String?> {
        Binding { chosen ?? calendars.first(where: \.isDefault)?.id } set: { id in
            guard let id else { return }
            chosen = id
            Task {
                do throws(AccountSettingsError) {
                    try await app.settings.setDefaultCalendar(id)
                    failed = false
                } catch {
                    failed = true
                }
            }
        }
    }

    /// The calendar's name, with its account's when another account has a calendar too.
    private func label(_ cal: CalendarRow, among calendars: [CalendarRow]) -> String {
        guard Set(calendars.map(\.account)).count > 1,
            let account = app.engineAccounts.first(where: { $0.id == cal.account })
        else { return cal.name }
        return cal.name + " · " + (account.name.isEmpty ? account.address : account.name)
    }
}

/// Keys of the settings kept in `UserDefaults` (nothing secret).
public enum SettingsKeys {
    /// Bool, off unless turned on: the Mac app checks once a day for a newer version.
    public static let checkForUpdates = "checkForUpdatesAutomatically"
    /// String (`X.Y.Z`): the last version whose What's new this device showed or passed over.
    public static let whatsNewSeen = "whatsNewSeen"
    /// Bool, on unless turned off: the Inbox is split into Focused and Other.
    public static let focusedInbox = "focusedInbox"
    /// Bool, on unless turned off: iOS is asked to wake the app now and then to fetch new mail.
    public static let backgroundRefresh = "backgroundRefresh"
    /// String (a `SwipeAction`'s raw value): what a swipe from the left edge of a mail row does; Flag until chosen.
    public static let swipeLeading = "swipeLeading"
    /// The same for a swipe from the right edge; Delete until chosen.
    public static let swipeTrailing = "swipeTrailing"
    /// String (an account's id): who new mail is from when no account is in view; the first account until chosen.
    public static let defaultAccount = "defaultAccount"
    /// String (a `CalendarMode`'s raw value): the view the calendar was last left in; 3 Day, or Week on a
    /// wide screen, until chosen.
    public static let calendarMode = "calendarMode"
    /// String (a `WeekMode`'s raw value): the week a phone on its side shows; Week until chosen.
    public static let calendarWeekMode = "calendarWeekMode"
    /// [Int64] (calendar ids): the calendars shown; absent means every calendar.
    public static let shownCalendars = "shownCalendars"
    /// [String: Int] (a calendar id's raw value as text, 0xRRGGBB): the colours the owner chose for
    /// calendars over their own (`CalendarColors`).
    public static let calendarColors = "calendarColors"
    /// Data (a `DoNotDisturb`), kept in the app group's defaults so the notification extension reads it.
    public static let doNotDisturb = DoNotDisturb.defaultsKey
    /// Bool, on unless turned off: the Mac window's Today pane stands beside the mail.
    public static let macTodayPane = "macTodayPane"
    /// Double, points: the width the Today pane was dragged to.
    public static let macTodayPaneWidth = "macTodayPaneWidth"
    /// Double, points: the width the Mac calendar's event details were dragged to.
    public static let macEventPaneWidth = "macEventPaneWidth"
    /// Double, points: the width the Mac window's list (mail, contacts) was dragged to.
    public static let macListWidth = "macListWidth"
    /// String (`MacSidebarSections.stored`): the Mac sidebar's folded sections, one per line.
    public static let macSidebarFolded = "macSidebarFolded"
}
