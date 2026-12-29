// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI
import UniformTypeIdentifiers

/// What a part of Settings opens over itself (a help item, the restore of a setup, Add subscribed
/// calendar; the setup file's picker is `AccountSetupModel.isPickingSetupFile`), held by the root
/// that draws the parts so it outlives the row.
struct SettingsPartHost {
    var helpItem: HelpItemSheet?
    var restoringSetup: SetupFileRequest?
    var isAddingSubscription = false
    var subscriptionAddsClosed = 0
}

extension View {
    /// Presents what the parts of Settings open: attach it once, to the root that draws them.
    func settingsPartHost(_ host: Binding<SettingsPartHost>, app: AppModel) -> some View {
        let helpItem = Binding(get: { host.wrappedValue.helpItem }, set: { host.wrappedValue.helpItem = $0 })
        let picking = Bindable(app.setup).isPickingSetupFile
        let restoring = Binding(
            get: { host.wrappedValue.restoringSetup }, set: { host.wrappedValue.restoringSetup = $0 })
        let adding = Binding(
            get: { host.wrappedValue.isAddingSubscription }, set: { host.wrappedValue.isAddingSubscription = $0 })
        return
            self
            .closesForQuit(helpItem)
            .sheet(item: helpItem) { sheet in
                app.modules.helpItem(id: sheet.id)?.content(app: app) { helpItem.wrappedValue = nil }.sheetSize(.form)
            }
            .closesForQuit(adding)
            .sheet(
                isPresented: adding, onDismiss: { host.wrappedValue.subscriptionAddsClosed &+= 1 },
                content: { SubscriptionAddView(model: SubscriptionAddModel(app: app)).sheetSize(.form) })
            .closesForQuit(picking)
            .fileImporter(isPresented: picking, allowedContentTypes: [.outwrightSetup, .data]) { result in
                guard case .success(let url) = result else { return }
                restoring.wrappedValue = SetupFileRequest(url: url)
            }
            .closesForQuit(restoring)
            .sheet(item: restoring) { RestoreSetupView(app: app, url: $0.url).sheetSize(.form) }
    }
}

/// One part of Settings as a run of sections: its own rows, then the sections modules put in it.
/// The phone's page of the part and the Mac window's draw it so.
struct SettingsPartView: View {
    let app: AppModel
    let part: SettingsPart
    let layout: SettingsLayout
    let platform: SettingsPlatform
    @Binding var host: SettingsPartHost

    var body: some View {
        switch part {
        case .accounts:
            AccountsPartRows(app: app)
            SubscriptionsSection(
                app: app, isAdding: $host.isAddingSubscription, addsClosed: host.subscriptionAddsClosed)
            moduleSections
        case .general:
            GeneralPartRows(app: app, platform: platform)
            moduleSections
        case .devices:
            moduleSections
            SetupSection(app: app)
        case .commandLine:
            moduleSections
            #if os(macOS)
            MacAgentRulesSettings(app: app)
            #endif
        case .advanced:
            AdvancedPartRows(app: app)
            moduleSections
        case .help:
            helpSection
            moduleSections
        case .about:
            moduleSections
            AboutPartRows(app: app, platform: platform)
        }
    }

    @ViewBuilder private var moduleSections: some View {
        ForEach(layout.sections(in: part), id: \.self) { index in
            if app.modules.settingsSections.indices.contains(index) {
                app.modules.settingsSections[index].section()
            }
        }
    }

    /// Help, together: the topics, then what the build's modules add and show now (`Modules.shownHelpItems`).
    @ViewBuilder private var helpSection: some View {
        if app.modules.hasHelp || !app.modules.shownHelpItems.isEmpty {
            Section {
                if app.modules.hasHelp {
                    PageLink {
                        HelpListView(topics: app.modules.helpTopics)
                    } label: {
                        ModuleLabel("Help", systemImage: Icons.help)
                    }
                    .accessibilityIdentifier("settings.help")
                }
                ForEach(app.modules.shownHelpItems, id: \.id) { item in
                    Button { host.helpItem = HelpItemSheet(id: item.id) } label: { Text(item.title) }
                        .accessibilityIdentifier(item.id)
                }
            }
        }
    }
}

/// Accounts: each account opening its page, and Add account.
private struct AccountsPartRows: View {
    let app: AppModel
    @State private var isAddingAccount = false

    var body: some View {
        Section {
            ForEach(app.heldAccounts) { account in
                NavigationLink(value: SettingsPage.account(account.id)) {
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
                            } else if account.off {
                                Text(ui: "Off on this device")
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
        }
        // Add account is pushed on Settings' own stack, so closing it lands back here.
        .navigationDestination(isPresented: $isAddingAccount) {
            AddAccountView(app: app, placement: .pushed)
        }
    }
}

/// General: what is the same for every account.
private struct GeneralPartRows: View {
    let app: AppModel
    let platform: SettingsPlatform
    @AppStorage(SettingsKeys.focusedInbox) private var focusedInbox = true
    @AppStorage(SettingsKeys.backgroundRefresh) private var backgroundRefresh = true
    @AppStorage(SettingsKeys.checkForUpdates) private var checkForUpdates = true
    /// Swipe right is a swipe from the leading edge of a row, swipe left from the trailing one.
    @AppStorage(SettingsKeys.swipeLeading) private var swipeRight = SwipeAction.leadingDefault.rawValue
    @AppStorage(SettingsKeys.swipeTrailing) private var swipeLeft = SwipeAction.trailingDefault.rawValue
    @AppStorage(SettingsKeys.defaultAccount) private var defaultAccount = ""
    /// The calendars new events can go to, as the engine has them.
    @State private var writableCalendars: [CalendarRow] = []
    /// The calendars could not be read, so the default one can't be shown.
    @State private var calendarsFailed = false

    var body: some View {
        if app.engineAccounts.count > 1 {
            Section {
                Picker(selection: defaultAccountSelection) {
                    ForEach(app.engineAccounts) { account in
                        Text(verbatim: account.name).tag(account.id)
                    }
                } label: {
                    Text(ui: "Default account")
                }
                .accessibilityIdentifier("settings.defaultAccount")
            } footer: {
                Text(ui: "New mail is sent from the default account when no account is open.")
            }
        }
        calendar
        Section {
            Toggle(isOn: $focusedInbox) { Text(ui: "Focused Inbox") }
                .accessibilityIdentifier("settings.focusedInbox")
                .onChange(of: focusedInbox) { app.showBadge() }
            if platform == .phone {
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
            }
            PictureSendersLink(app: app)
        } header: {
            Text(ui: "Mail")
        } footer: {
            Text(ui: "Focused Inbox sorts mail from people apart from newsletters and the like.")
        }
        UndoSendSection()
        DownloadSpaceSection(app: app)
        if platform == .phone {
            // Mail's too, under its own footer.
            Section {
                Toggle(isOn: $backgroundRefresh) { Text(ui: "Background refresh") }
                    .accessibilityIdentifier("settings.backgroundRefresh")
            } footer: {
                Text(ui: "Fetches new mail now and then while Outwright is closed. iOS decides when.")
            }
            Section {
                Toggle(isOn: Binding(get: { app.lock.isOn }, set: { app.lock.setOn($0) })) {
                    Text(ui: "App lock")
                }
                .accessibilityIdentifier("settings.appLock")
            } header: {
                Text(ui: "Privacy")
            } footer: {
                if AppLock.deviceUsesTouchID {
                    // swiftlint:disable:next line_length
                    Text(ui: "Outwright asks for Touch ID or your passcode each time you open it, and hides your mail in the app switcher.")
                } else {
                    // swiftlint:disable:next line_length
                    Text(ui: "Outwright asks for Face ID or your passcode each time you open it, and hides your mail in the app switcher.")
                }
            }
        } else {
            Section {
                Toggle(isOn: $checkForUpdates) { Text(ui: "Check for updates automatically") }
            } header: {
                Text(ui: "Updates")
            } footer: {
                Text(ui: "Once a day Outwright checks whether a newer version is out.")
            }
        }
    }

    @ViewBuilder private var calendar: some View {
        Group {
            if calendarsFailed {
                Section { Text(ui: "The calendar couldn't be read. Try again.").foregroundStyle(Theme.delete) }
            } else if !writableCalendars.isEmpty {
                DefaultCalendarSection(app: app, calendars: writableCalendars)
            }
        }
        .task(id: app.calendarChanges) {
            let rows = await app.settings.writableCalendars()
            calendarsFailed = rows == nil
            if let rows { writableCalendars = rows }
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
}

/// About: the version and what is new (phone), the licences.
private struct AboutPartRows: View {
    let app: AppModel
    let platform: SettingsPlatform

    var body: some View {
        Section {
            LabeledContent {
                Text(verbatim: EngineBuild.version)
            } label: {
                Text(ui: "Version")
            }
            if let latest = app.usage.whatsNewLatest {
                PageLink {
                    WhatsNewView(screen: latest).navigationTitle(Text(ui: "What's New")).inlineNavigationTitle()
                } label: { Text(ui: "What's New") }
                    .accessibilityIdentifier("settings.whatsNew")
            }
            PageLink { LicensesView(added: app.modules.licences) } label: { Text(ui: "Licences") }
                .accessibilityIdentifier("settings.licences")
            if platform == .phone {
                Text(
                    uiNamingDevice: """
                        Open source under the MIT or Apache 2.0 licence. \
                        Your mail stays on this phone and your own servers.
                        """)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
            }
        } footer: {
            if platform == .mac {
                Text(
                    ui: """
                        Open source under the MIT or Apache 2.0 licence. \
                        Your mail stays on this Mac and your own servers.
                        """)
            }
        }
    }
}
