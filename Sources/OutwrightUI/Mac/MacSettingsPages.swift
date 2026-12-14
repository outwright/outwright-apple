// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import OutwrightClient
import SwiftUI

/// Accounts: the accounts down the side with Add under them, and the chosen one's settings beside
/// them, as the phone's account page has them. Moving them to another device is in Advanced.
struct MacAccountsSettings: View {
    let app: AppModel
    @Binding var chosen: String?
    /// An extra address of the chosen account whose page is to open over it.
    @Binding var opening: String?
    @State private var isAdding = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $chosen) {
                    ForEach(app.engineAccounts) { account in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: account.name.isEmpty ? account.address : account.name).lineLimit(1)
                            Text(verbatim: account.address).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .attentionDot(!app.attention(for: account.id).isEmpty, ring: .clear)
                        .tag(account.id)
                    }
                    ForEach(app.engineLeaving) { leaving in
                        LeavingAccountRow(leaving, removal: app.settings.removal)
                    }
                }
                .listStyle(.sidebar)
                Divider()
                HStack(spacing: 4) {
                    Button { isAdding = true } label: { Image(systemName: Icons.add) }
                        .help(Text(ui: "Add account"))
                        .accessibilityLabel(Text(ui: "Add account"))
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(6)
            }
            .frame(width: 210)
            // The account being removed stays in view until its mail is gone.
            .disabled(app.settings.removal != nil)
            Divider()
            NavigationStack {
                if let account = app.engineAccounts.first(where: { $0.id == chosen }) {
                    AccountSettingsView(app: app, account: account, opening: $opening)
                        .id(account.id)
                } else if app.engineAccounts.isEmpty {
                    NoAccountView(app: app, icon: Icons.settings, message: "Add an account to read your mail.")
                } else {
                    ContentUnavailableView {
                        Label { Text(ui: "No account selected") } icon: { Image(systemName: "at") }
                    }
                }
            }
            // On the stack, so the pages pushed from the account's (Addresses, an address, Servers) are grouped too.
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: app.engineAccounts.map(\.id), initial: true) { _, ids in
            if let chosen, ids.contains(chosen) { return }
            chosen = ids.first
        }
        .closesForQuit($isAdding)
        .sheet(isPresented: $isAdding) { AddAccountSheet(app: app, placement: .sheet).sheetSize(.form) }
    }
}

#endif
