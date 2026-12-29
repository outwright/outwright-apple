// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// An account's Notifications on its page: its switch, and under it what the build's plan says of
/// push when push is not included. An account turned off on this
/// device has none.
struct AccountNotificationsSections: View {
    let app: AppModel
    let account: EngineAccount

    var body: some View {
        if !account.off {
            AccountNotifications(app: app, account: account)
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

/// One account's switch, owning its model so a redraw of the page keeps it.
struct AccountNotifications: View {
    let app: AppModel
    let account: EngineAccount
    @State private var model: NotificationsToggleModel

    init(app: AppModel, account: EngineAccount) {
        self.app = app
        self.account = account
        _model = State(initialValue: app.push.notificationsToggle(for: account))
    }

    var body: some View {
        NotificationsSection(
            account: account, model: model, openSystemSettings: app.push.openSystemSettings, headed: false)
            .task { await model.load() }
    }
}
