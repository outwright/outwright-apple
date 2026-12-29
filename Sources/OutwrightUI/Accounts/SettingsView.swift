// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI
import UniformTypeIdentifiers

/// Settings on the phone and the iPad: a short list of the parts (`SettingsPart`), each opening its own
/// page, named and ordered as the Mac's Settings window has them, so a place in Settings is the same
/// on every device. Everything about an account is on its page, under Accounts.
/// Each setting is in one place only.
struct SettingsView: View {
    let app: AppModel
    @Environment(\.dismiss) private var dismiss
    /// The pages over the list; settings opened from a sync problem starts at its account's.
    @State private var path: [SettingsPage]
    /// The extra address of that account whose page opens over it, until it has.
    @State private var openingAddress: String?
    @State private var host = SettingsPartHost()

    init(app: AppModel) {
        self.app = app
        _path = State(initialValue: SettingsPath.opening(account: app.settingsAccount))
        _openingAddress = State(initialValue: app.settingsAddress)
    }

    private var layout: SettingsLayout {
        let advanced = !AdvancedAccounts.listed(app.heldAccounts, settings: app.modules.advancedAccountSettings).isEmpty
        return SettingsLayout(
            sections: app.modules.settingsSections, platform: .phone, advanced: advanced,
            help: app.modules.hasHelp || !app.modules.shownHelpItems.isEmpty)
    }

    var body: some View {
        let keeps = app.modules.setupKeeping != nil
        NavigationStack(path: $path) {
            List(layout.parts, id: \.self) { part in
                NavigationLink(value: SettingsPage.part(part)) {
                    Label { Text(ui: part.title(keeps: keeps)) } icon: {
                        Image(systemName: part.icon(keeps: keeps))
                            .attentionDot(part == .accounts && !app.attention.isEmpty, ring: Theme.groupedRow)
                    }
                }
                .accessibilityIdentifier("settings.part.\(part)")
            }
            .navigationTitle(Text(ui: "Settings"))
            .inlineNavigationTitle()
            .safeAreaInset(edge: .top, spacing: 0) { SettingsBanners(app: app) }
            .navigationDestination(for: SettingsPage.self) { page in
                switch page {
                case .part(let part):
                    List { SettingsPartView(app: app, part: part, layout: layout, platform: .phone, host: $host) }
                        .navigationTitle(Text(ui: part.title(keeps: keeps)))
                        .inlineNavigationTitle()
                        .toolbar { done }
                case .account(let id):
                    if let account = app.heldAccounts.first(where: { $0.id == id }) {
                        AccountSettingsView(app: app, account: account, opening: $openingAddress)
                    }
                }
            }
            // An account removed while its page is open: the page closes.
            .onChange(of: app.heldAccounts.map(\.id)) { _, held in
                path = SettingsPath.keeping(path, held: held)
            }
            // Asked for again while open (a page of a module's opening an account): it goes there.
            .onChange(of: app.settingsSheetRequests) {
                path = SettingsPath.opening(account: app.settingsAccount)
                openingAddress = app.settingsAddress
            }
            .toolbar { done }
        }
        // On the stack, so what a part opens shows over whichever page is open.
        .settingsPartHost($host, app: app)
        .onAppear { PerfMarks.shown(.sheet, content: UUID()) }
    }

    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button { dismiss() } label: { Text(ui: "Done") }
        }
    }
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
    /// Bool, off unless turned on: the phone and tablet app asks for Face ID or the passcode each
    /// time it comes to the front (`AppLock`).
    public static let appLock = "appLock"
    /// Bool, off unless turned on: the Mac app checks once a day for a newer version.
    public static let checkForUpdates = "checkForUpdatesAutomatically"
    /// String (`X.Y.Z`): the last version whose What's new this device showed or passed over.
    public static let whatsNewSeen = "whatsNewSeen"
    /// Bool, on unless turned off: a message sent waits a few seconds, with Undo in the toast (`UndoSend`).
    public static let undoSend = "undoSend"
    /// Int, seconds (one of `UndoSend.delays`), 10 until chosen: how long a sent message waits for Undo.
    public static let undoSendDelay = "undoSendDelay"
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
