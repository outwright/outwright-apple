// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// One account's Notifications switch in Settings, headed by the account, and under it how its new
/// mail is announced or what went wrong. Renders only: the page owns and loads the model.
struct NotificationsSection: View {
    let account: EngineAccount
    let model: NotificationsToggleModel
    var openSystemSettings: (@MainActor () -> Void)?
    /// The section is headed by the account; off on the account's own page.
    var headed = true

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { model.isOn }, set: { isOn in Task { await model.set(isOn) } })) {
                HStack {
                    Text(ui: "Notifications")
                    // Switching waits for the servers (push off and on), the switch held meanwhile.
                    if model.isWorking {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier("settings.notifications.\(account.address)")
        } header: {
            if headed {
                Text(verbatim: account.name.isEmpty || account.name == account.address
                    ? account.address : "\(account.name) (\(account.address))")
            }
        } footer: {
            NotificationsStatus(model: model, openSystemSettings: openSystemSettings)
        }
    }
}

/// What the Notifications switch says under it: what went wrong, or how new mail is announced.
struct NotificationsStatus: View {
    let model: NotificationsToggleModel
    var openSystemSettings: (@MainActor () -> Void)?
    @AppStorage(SettingsKeys.backgroundRefresh) private var backgroundRefresh = true
    /// Read so the line is drawn again on the return from iOS's Settings.
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        content.id(scenePhase)
    }

    @ViewBuilder private var content: some View {
        if let message = model.message, !(model.isOn && message.isNotSetUp) {
            messageText(message)
        } else if let arrival = model.arrival(refreshOn: backgroundRefresh) {
            arrivalText(arrival)
        }
    }

    @ViewBuilder private func messageText(_ message: NotificationsMessage) -> some View {
        switch message {
        case .permissionDenied:
            Text(ui: "Outwright isn't allowed to notify. Allow it in the Settings app.")
        case .limit:
            Text(ui: "Notifications are already on for 10 mailboxes. Switch them off for one first.")
        case .failed:
            Text(ui: "Notifications couldn't be changed on the server. Try again later.")
        case .notChanged:
            Text(ui: "Notifications couldn't be changed. Try again.")
        case .serverRefused:
            Text(ui: "The mail server refused to set up push.")
        case .ourFault(told: true):
            Text(ui: "Push couldn't be set up because of a fault on our side. We've been told and are fixing it.")
        case .ourFault(told: false):
            Text(ui: "Push couldn't be set up because of a fault on our side. Try again later.")
        case let .notSetUp(guide):
            notSetUp(guide)
        case .dropped:
            Text(ui: "Push stopped: the address it came through is gone.")
        }
    }

    @ViewBuilder private func arrivalText(_ arrival: NewMailArrival) -> some View {
        switch arrival {
        case .push:
            Text(ui: "New mail is announced at once, by push.")
        case .asItArrives:
            Text(ui: "New mail is announced as it arrives.")
        case .refreshOff(inSystem: false):
            Text(ui: "Background refresh is off under General, so no new mail is announced.")
        case .refreshOff(inSystem: true):
            VStack(alignment: .leading, spacing: 4) {
                Text(ui: "Background App Refresh is off for Outwright in iOS Settings, so no new mail is announced.")
                if let openSystemSettings {
                    Button { openSystemSettings() } label: { Text(ui: "Open Settings") }
                        .accessibilityIdentifier("settings.notifications.openSystemSettings")
                }
            }
        case let .background(why):
            VStack(alignment: .leading, spacing: 4) {
                switch why {
                case .noServerPush?:
                    Text(ui: "This mail server has no push.")
                case let .notSetUp(guide)?:
                    notSetUp(guide)
                case nil:
                    EmptyView()
                }
                Text(ui: "New mail is fetched in the background when iOS allows, so a notification can be late.")
            }
        }
    }

    @ViewBuilder private func notSetUp(_ guide: URL?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ui: "This mail server is not set up for push. Its owner can set it up:")
            if let guide {
                Link(destination: guide) { Text(ui: "How to set up push") }
            }
        }
    }
}

extension NotificationsMessage {
    var isNotSetUp: Bool {
        if case .notSetUp = self { return true }
        return false
    }
}
