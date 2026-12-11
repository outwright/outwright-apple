// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

extension EngineAccount {
    /// The letters on the account's badge: the owner's initials for it, else its name's.
    nonisolated var badgeInitials: String {
        let own = initials.trimmingCharacters(in: .whitespaces)
        return own.isEmpty ? Avatar.initials(name: name, email: address, numbers: true) : own.uppercased()
    }
}

/// All accounts, one badge each, and plus: in the drawer's column on a phone, in the tab rail on an iPad.
struct AccountBadges: View {
    @Bindable var app: AppModel
    @Bindable var model: DrawerModel
    let diameter: CGFloat
    /// In the iPad's rail the list beside the sidebar follows the account chosen; in the drawer the
    /// folder chosen next decides.
    var listFollows = false

    var body: some View {
        if app.engineAccounts.count > 1 {
            badge(selected: model.selected == nil) {
                Circle()
                    .fill(Theme.accent)
                    .overlay {
                        Image(systemName: Icons.allAccounts).font(.title3.weight(.semibold))
                            .foregroundStyle(Theme.onAccent)
                    }
            } action: {
                model.selected = nil
                if listFollows { app.showAccount(nil) }
            }
            .accessibilityLabel(Text(ui: "All accounts"))
        }
        ForEach(model.accounts) { account in
            badge(selected: model.selected == account.id) {
                Avatar(account: account, size: diameter)
            } action: {
                model.selected = account.id
                if listFollows { app.showAccount(account.id) }
            }
            .accessibilityLabel(Text(account.address))
            .attentionDot(!app.attention(for: account.id).isEmpty, ring: Theme.drawerBackground)
        }
        Button {
            app.isAddingAccount = true
        } label: {
            Circle()
                .fill(Theme.background)
                .overlay(Circle().stroke(Theme.separator))
                .overlay(Image(systemName: Icons.add).font(.title2).foregroundStyle(.primary))
                .frame(width: diameter, height: diameter)
        }
        .accessibilityLabel(Text(ui: "Add account"))
    }

    private func badge(
        selected: Bool, @ViewBuilder content: () -> some View, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            content()
                .frame(width: diameter, height: diameter)
                .padding(3)
                .overlay(Circle().stroke(selected ? Theme.accent : .clear, lineWidth: 3))
        }
        .buttonStyle(.plain)
    }
}
