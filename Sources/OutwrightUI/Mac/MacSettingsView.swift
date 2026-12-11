// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
public import SwiftUI
import OutwrightClient

/// Which settings tab each group goes to, and which tabs there are: the app's own (General,
/// Accounts, Notifications, Signature, Calendar, Advanced) always, and a module's group (Privacy and
/// statistics, Command line and agents) once a module registers a section there.
public struct MacSettingsTabs {
    /// For each tab, the indexes of `sections` that go there, in their order.
    private let placed: [SettingsGroup: [Int]]

    @MainActor public init(sections: [any SettingsSection]) {
        var placed: [SettingsGroup: [Int]] = [:]
        for (index, section) in sections.enumerated() { placed[section.settingsGroup, default: []].append(index) }
        self.placed = placed
    }

    public static let own: [SettingsGroup] = [.general, .accounts, .notifications, .signature, .calendar, .advanced]

    public var tabs: [SettingsGroup] {
        SettingsGroup.allCases.filter { Self.own.contains($0) || placed[$0]?.isEmpty == false }
    }

    public func sections(in tab: SettingsGroup) -> [Int] { placed[tab] ?? [] }
}

/// The Mac's Settings window (⌘,): a tab per group, built from the same screens the phone's
/// Settings has. Its sheets close when the app quits, and closing the window leaves nothing waiting.
public struct MacSettingsView: View {
    let app: AppModel
    @State private var tab: SettingsGroup = .general
    /// The account chosen on the Accounts tab.
    @State private var account: String?
    /// The extra address of that account whose page was asked for, until it opens.
    @State private var address: String?
    /// The window has shown: its page is made now.
    @State private var shown = false

    public init(app: AppModel) {
        self.app = app
    }

    public var body: some View {
        let tabs = MacSettingsTabs(sections: app.modules.settingsSections)
        TabView(selection: $tab) {
            ForEach(tabs.tabs, id: \.self) { group in
                // Only the page in front is made, and only once the window shows: the window opens
                // with its tabs alone, then builds the one page, and each other when its tab is chosen.
                Group {
                    if group == tab, shown {
                        // A page opened from a tab is a sheet: pushed, its back button would join the
                        // toolbar in front of the tabs and the toolbar would mark the wrong tab.
                        // The Signature page says it itself.
                        page(group, tabs: tabs).environment(\.opensPagesAsSheets, true)
                            .safeAreaInset(edge: .top, spacing: 0) {
                                if group != .signature { NotSavedBanner(app: app) }
                            }
                    } else {
                        Color.clear
                    }
                }
                    .tabItem { Label { Text(ui: Self.title(group)) } icon: { Image(systemName: Self.icon(group)) } }
                    .tag(group)
            }
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 460, idealHeight: 560)
        .sheetRoom()
        .task { shown = true }
        .environment(app)
        // An account's settings asked for (a banner, the sidebar's account menu): its tab opens.
        .onChange(of: app.settingsWindowRequests, initial: true) { _, _ in
            guard let asked = app.takeSettingsPlace() else { return }
            account = asked.account
            address = asked.address
            tab = .accounts
        }
    }

    @ViewBuilder private func page(_ group: SettingsGroup, tabs: MacSettingsTabs) -> some View {
        switch group {
        case .accounts:
            MacAccountsSettings(app: app, chosen: $account, opening: $address)
        case .signature:
            SignatureSettings(app: app)
        default:
            NavigationStack {
                Form {
                    switch group {
                    case .general: MacGeneralSettings(app: app)
                    case .notifications: NotificationsSettingsSections(app: app)
                    case .calendar: MacCalendarSettings(app: app)
                    case .advanced: MacAdvancedSettings(app: app)
                    default: EmptyView()
                    }
                    ForEach(tabs.sections(in: group), id: \.self) { index in
                        if app.modules.settingsSections.indices.contains(index) {
                            app.modules.settingsSections[index].section()
                        }
                    }
                    if group == .commandLine {
                        MacAgentRulesSettings(app: app)
                    }
                }
            }
            // On the stack, so a screen pushed from a section (Move to another device) is grouped too.
            .formStyle(.grouped)
        }
    }

    static func title(_ group: SettingsGroup) -> LocalizedStringKey {
        switch group {
        case .general: "General"
        case .accounts: "Accounts"
        case .notifications: "Notifications"
        case .signature: "Signature"
        case .calendar: "Calendar"
        case .privacy: "Privacy and statistics"
        case .commandLine: "Command line and agents"
        case .advanced: "Advanced"
        }
    }

    static func icon(_ group: SettingsGroup) -> String {
        switch group {
        case .general: Icons.settings
        case .accounts: "at"
        case .notifications: Icons.bell
        case .signature: Icons.signed
        case .calendar: Icons.calendar
        case .privacy: "hand.raised"
        case .commandLine: "terminal"
        case .advanced: "gearshape.2"
        }
    }
}

/// General: how mail is sorted, who it is from, how far back it is kept and downloaded, and what the
/// build adds (Plus).
private struct MacGeneralSettings: View {
    let app: AppModel
    @AppStorage(SettingsKeys.focusedInbox) private var focusedInbox = true
    @AppStorage(SettingsKeys.defaultAccount) private var defaultAccount = ""
    @AppStorage(SettingsKeys.checkForUpdates) private var checkForUpdates = false

    var body: some View {
        Section {
            Toggle(isOn: $focusedInbox) { Text(ui: "Focused Inbox") }
                .onChange(of: focusedInbox) { app.showBadge() }
            if app.engineAccounts.count > 1 {
                Picker(selection: Binding {
                    app.shownDefaultAccount(defaultAccount)
                } set: { defaultAccount = $0 }) {
                    ForEach(app.engineAccounts) { Text(verbatim: $0.name).tag($0.id) }
                } label: {
                    Text(ui: "Default account")
                }
            }
            PictureSendersLink(app: app)
        } header: {
            Text(ui: "Mail")
        } footer: {
            Text(ui: "Focused Inbox sorts mail from people apart from newsletters and the like.")
        }
        MailSyncSections(app: app)
        Section {
            Toggle(isOn: $checkForUpdates) { Text(ui: "Check for updates automatically") }
        } header: {
            Text(ui: "Updates")
        } footer: {
            Text(ui: "Once a day Outwright asks GitHub whether a newer version is out. Nothing about you is sent.")
        }
    }
}

/// Calendar: where new events go, and the calendars subscribed to.
private struct MacCalendarSettings: View {
    let app: AppModel
    @State private var writableCalendars: [CalendarRow] = []
    /// The calendars could not be read, so the default one can't be shown.
    @State private var calendarsFailed = false
    @State private var isAddingSubscription = false
    @State private var subscriptionAddsClosed = 0

    var body: some View {
        Group {
            if calendarsFailed {
                Section { Text(ui: "The calendar couldn't be read. Try again.").foregroundStyle(Theme.delete) }
            } else if !writableCalendars.isEmpty {
                DefaultCalendarSection(app: app, calendars: writableCalendars)
            }
            SubscriptionsSection(app: app, isAdding: $isAddingSubscription, addsClosed: subscriptionAddsClosed)
                .closesForQuit($isAddingSubscription)
                .sheet(
                    isPresented: $isAddingSubscription, onDismiss: { subscriptionAddsClosed &+= 1 },
                    content: { SubscriptionAddView(model: SubscriptionAddModel(app: app)).sheetSize(.form) })
        }
        .task(id: app.calendarChanges) {
            let rows = await app.settings.writableCalendars()
            calendarsFailed = rows == nil
            if let rows { writableCalendars = rows }
        }
    }
}

/// Advanced: the setup's backup and moves, and the licences. The version is in Outwright › About.
private struct MacAdvancedSettings: View {
    let app: AppModel
    @State private var isPickingSetup = false
    @State private var restoringSetup: SetupFileRequest?

    var body: some View {
        SetupSection(app: app, isPicking: $isPickingSetup)
            .closesForQuit($isPickingSetup)
            .fileImporter(isPresented: $isPickingSetup, allowedContentTypes: [.outwrightSetup, .data]) { result in
                guard case .success(let url) = result else { return }
                restoringSetup = SetupFileRequest(url: url)
            }
            .closesForQuit($restoringSetup)
            .sheet(item: $restoringSetup) { RestoreSetupView(app: app, url: $0.url).sheetSize(.form) }
        Section {
            PageLink { LicensesView() } label: { Text(ui: "Licences") }
        } footer: {
            Text(
                ui: """
                    Open source under the MIT or Apache 2.0 licence. \
                    Your mail stays on this Mac and your own servers.
                    """)
        }
    }
}
#endif
