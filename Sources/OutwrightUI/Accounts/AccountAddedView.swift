// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// How Add account ended.
struct AddAccountOutcome {
    let account: EngineAccount
    /// The address was already on the phone and its sign-in was renewed.
    let signedInAgain: Bool
}

extension AddAccountOutcome {
    /// What the account's servers refused at the add (an address book or calendar address asked with
    /// the password), told on the screen at once, before its first sync shows it on the banner.
    @MainActor var problem: SyncProblem? { signedInAgain ? nil : AppModel.problem(account) }
}

/// What follows Add account: the account is on the phone, with Add another account and Done. An
/// account only signed in again is told about for a moment, and the screen closes by itself.
struct AccountAddedView: View {
    let outcome: AddAccountOutcome
    let addAnother: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: Icons.succeeded)
                .font(.system(size: 64))
                .foregroundStyle(Theme.success)
                .accessibilityHidden(true)
            if outcome.signedInAgain {
                Text(ui: "Signed in again to \(outcome.account.address)")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("addAccount.signedInAgain")
            } else {
                Text(ui: "Account added")
                    .font(.title3.weight(.semibold))
                HStack(spacing: 12) {
                    Avatar(account: outcome.account, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(outcome.account.name)
                        Text(outcome.account.address)
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                .accessibilityElement(children: .combine)
                if let problem = outcome.problem {
                    Label {
                        Text(verbatim: problem.reason)
                    } icon: {
                        Image(systemName: Icons.warning).foregroundStyle(Theme.warning)
                    }
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("addAccount.problem")
                }
            }
            Spacer()
            if !outcome.signedInAgain {
                VStack(spacing: 12) {
                    Button(action: done) {
                        Text(ui: "Done").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("addAccount.done")
                    Button(action: addAnother) {
                        Text(ui: "Add another account").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("addAccount.another")
                }
                .controlSize(.large)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}
