// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Reset account's state on its page: its question, its failure, what it would lose, and whether
/// this page runs it.
struct ResettingPage {
    var isConfirming = false
    var failed = false
    var unsent = UnsentWork(changes: 0, messages: 0)
    var isRunning = false
    /// Reading what would be lost, before the question: the button shows it working.
    var isChecking = false
}

/// A button's title with a spinner beside it while what it asks is being read, so a press is never
/// met with nothing.
struct CheckingLabel: View {
    let title: Text
    let checking: Bool

    var body: some View {
        HStack(spacing: 6) {
            title
            if checking { ProgressView().controlSize(.small) }
        }
    }
}

/// Reset account: what is kept here of the account's mail, calendars and contacts is deleted and
/// downloaded again from the server, the account and its settings kept. The page stays open while
/// it runs, covered by its progress.
extension AccountSettingsView {
    /// This account is being reset: by this page, or by one left while it ran (the Mac's Settings).
    var isResettingThis: Bool { resetting.isRunning || app.settings.reset?.account == account.id }

    /// While the account's mail is deleted, which takes a while on a large mailbox: the owner sees
    /// it working, and nothing else is changed meanwhile.
    @ViewBuilder func progressCover(removing: Bool) -> some View {
        if removing {
            RemovingAccountView(progress: app.settings.removal?.progress)
        } else if isResettingThis {
            RemovingAccountView(progress: app.settings.reset?.progress, resetting: true)
        }
    }

    /// The button, above Remove account, with its question and its failure.
    var resetButton: some View {
        Button(role: .destructive) {
            resetting.isChecking = true
            Task {
                defer { resetting.isChecking = false }
                // What would be lost can't be read: nothing is reset unwarned.
                guard let work = await app.settings.unsentWork(of: account.id) else {
                    resetting.failed = true
                    return
                }
                resetting.unsent = work
                resetting.isConfirming = true
            }
        } label: {
            CheckingLabel(title: Text(ui: "Reset account"), checking: resetting.isChecking)
        }
        .accessibilityIdentifier("account.reset")
        .disabled(
            resetting.isChecking || resetting.isRunning || app.settings.reset != nil || app.settings.removal != nil)
        .closesForQuit($resetting.isConfirming)
        .confirmationDialog(
            resetting.unsent.isEmpty
                ? Text(
                    ui: """
                        Reset this account? Its mail, calendars and contacts are deleted from this device and \
                        downloaded again from the server.
                        """)
                : Text(
                    ui: """
                        Unsent messages: \(resetting.unsent.messages). Changes the server hasn't got yet: \
                        \(resetting.unsent.changes). Resetting the account now loses them.
                        """),
            isPresented: $resetting.isConfirming, titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                resetAccount()
            } label: {
                Text(ui: "Reset account")
            }
            .accessibilityIdentifier("account.resetConfirm")
        }
        // On the button: a second alert on the form beside the others would never show.
        .closesForQuit($resetting.failed)
        .alert(Text(ui: "The account could not be reset."), isPresented: $resetting.failed) {
            Button { resetting.failed = false } label: { Text(ui: "OK") }
        }
    }

    private func resetAccount() {
        guard !resetting.isRunning, app.settings.reset == nil, app.settings.removal == nil else { return }
        resetting.isRunning = true
        Task {
            defer { resetting.isRunning = false }
            do {
                try await app.settings.resetAccount(account.id)
            } catch {
                resetting.failed = true
            }
        }
    }
}
