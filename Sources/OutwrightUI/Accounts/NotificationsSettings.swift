// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Settings › Notifications: every account's switch, with what its build offers under it, and once
/// at the end what the build's plan says of push when push is not included. The one place the
/// switches are.
struct NotificationsSettingsSections: View {
    let app: AppModel

    var body: some View {
        if app.engineAccounts.isEmpty {
            Text(ui: "Add an account to choose its notifications.").foregroundStyle(Theme.secondaryText)
        } else {
            ForEach(app.engineAccounts) { account in
                AccountNotifications(app: app, account: account)
            }
            if let offering = app.modules.offering, !offering.includes(.push) {
                Section {
                    PageLink { offering.page() } label: { offering.linkTitle() }
                        .accessibilityIdentifier("settings.notifications.offering")
                } footer: {
                    offering.note(for: .push)
                }
            }
        }
    }
}

/// Settings › Notifications as the phone opens it, on a page of its own.
struct NotificationsSettingsView: View {
    let app: AppModel

    var body: some View {
        Form {
            NotificationsSettingsSections(app: app)
        }
        .navigationTitle(Text(ui: "Notifications"))
        .inlineNavigationTitle()
    }
}

/// One account's switch, owning its model so a redraw of the page keeps it.
private struct AccountNotifications: View {
    let app: AppModel
    let account: EngineAccount
    @State private var model: NotificationsToggleModel

    init(app: AppModel, account: EngineAccount) {
        self.app = app
        self.account = account
        _model = State(initialValue: app.push.notificationsToggle(for: account))
    }

    var body: some View {
        NotificationsSection(account: account, model: model, alternative: app.modules.pushAlternative)
            .task { await model.load() }
    }
}
