// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// The page while an account is removed, or reset: a spinner, what is going on, and how many of its
/// messages are deleted so far once the engine tells.
struct RemovingAccountView: View {
    let progress: RemoveProgress?
    var resetting = false

    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Group {
                if resetting {
                    Text(ui: "Resetting the account")
                } else {
                    Text(ui: "Removing the account")
                }
            }
            .font(.headline)
            Text(ui: "Please wait while its mail is deleted from this device.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let progress, progress.total > 0 {
                Text(verbatim: Self.line(progress))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(resetting ? "account.resetting" : "account.removing")
    }

    nonisolated static func line(_ progress: RemoveProgress) -> String {
        String(
            format: L10n.string("%@ of %@ messages deleted"), progress.deleted.formatted(), progress.total.formatted())
    }
}
