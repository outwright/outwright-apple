// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The warning on a message marked phishing (the server's `$Phishing`, as its IANA registration
/// asks a client to show), with Not phishing, which tells the server otherwise.
struct PhishingBanner: View {
    let onNotPhishing: @MainActor () -> Void
    // swiftlint:disable:next line_length
    private static let explanation: LocalizedStringKey = "Your mail server marked it as an attempt to trick you. Don't open its links or reply with personal information."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ui: "This message may be phishing").font(.headline)
                    Text(ui: Self.explanation)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button(action: onNotPhishing) { Text(ui: "Not phishing") }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("message.notPhishing")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.warning.opacity(0.5)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.phishingWarning")
    }
}
