// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import OutwrightClient
import SwiftUI

/// Accounts, a page like the other parts: the accounts as rows, then the subscribed calendars, then
/// Add account and Add subscribed calendar as rows alike; an account or a calendar opens its page in
/// place, as the phone's Settings has it. Another device is the Devices page's.
struct MacAccountsSettings: View {
    let app: AppModel
    @Binding var host: SettingsPartHost
    @State private var subscriptions: [CalendarRow] = []

    var body: some View {
        Form {
            if app.heldAccounts.isEmpty && app.engineLeaving.isEmpty {
                NoAccountView(app: app, icon: Icons.settings, message: "Add an account to read your mail.")
            } else {
                Section {
                    ForEach(app.heldAccounts) { account in
                        PageLink {
                            LiveAccountPage(app: app, id: account.id, opening: .constant(nil))
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: account.name.isEmpty ? account.address : account.name).lineLimit(1)
                                Text(verbatim: account.address).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            .attentionDot(!app.attention(for: account.id).isEmpty, ring: .clear)
                        }
                        .accessibilityIdentifier("settings.account.\(account.id)")
                    }
                    ForEach(app.engineLeaving) { leaving in
                        LeavingAccountRow(leaving, removal: app.settings.removal)
                    }
                }
            }
            if !subscriptions.isEmpty {
                Section {
                    ForEach(subscriptions) { held in
                        PageLink {
                            SubscriptionView(app: app, subscription: held) { Task { await reloadSubscriptions() } }
                        } label: {
                            SubscriptionRow(subscription: held)
                        }
                        .accessibilityIdentifier("subscription.row")
                    }
                } header: {
                    Text(ui: "Subscribed calendars")
                }
            }
            Section {
                // Pushed as the phone's Settings pushes it, on the window's own stack.
                PageLink {
                    AddAccountView(app: app, placement: .pushed)
                } label: {
                    ModuleLabel("Add account", systemImage: Icons.add)
                }
                .accessibilityIdentifier("settings.addAccount")
                // A row like Add account's, not a button of its own kind: the add dialog opens over the page.
                Button { host.isAddingSubscription = true } label: {
                    ModuleLabel("Add subscribed calendar", systemImage: Icons.add)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("subscription.add")
            }
        }
        // The account being removed stays in view until its mail is gone.
        .disabled(app.settings.removal != nil)
        .task(id: host.subscriptionAddsClosed) { await reloadSubscriptions() }
    }

    private func reloadSubscriptions() async {
        if let read = await app.settings.readSubscriptions() { subscriptions = read }
    }
}

/// An account's page as the account is now, read at each drawing: a page opened earlier (or brought
/// back by ›) never shows a name or an address count from when it opened; nothing once it is gone.
struct LiveAccountPage: View {
    let app: AppModel
    let id: String
    @Binding var opening: String?

    var body: some View {
        if let account = app.heldAccounts.first(where: { $0.id == id }) {
            AccountSettingsView(app: app, account: account, opening: $opening)
        }
    }
}

#endif
