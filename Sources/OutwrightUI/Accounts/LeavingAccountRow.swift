// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// An account being removed, in the list of accounts: its address, that it is being removed, and
/// how many of its messages are deleted so far. Nothing else is done with it.
struct LeavingAccountRow: View {
    let address: String
    let progress: RemoveProgress

    /// The row of `leaving`, with the progress of its removal running now when it is the one.
    init(_ leaving: EngineLeavingAccount, removal: AccountRemoval?) {
        address = leaving.address
        progress = removal?.account == leaving.id ? removal?.progress ?? leaving.progress : leaving.progress
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: address).lineLimit(1).truncationMode(.middle)
            Text(ui: "Removing the account")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if progress.total > 0 {
                Text(verbatim: RemovingAccountView.line(progress))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("account.leaving")
    }
}
