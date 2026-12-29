// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// The line above a list message's text that leaves its list: asked first (a page through the link
/// confirmation, the engine's ways here), then working, then done or failed with Unsubscribe again.
struct UnsubscribeBanner: View {
    let offer: MailUnsubscribe
    let state: UnsubscribeState?
    let onUnsubscribe: @MainActor () -> Void
    @State private var asking = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: offer.done ? "checkmark.circle" : "envelope.badge")
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
            words
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if state == .working {
                ProgressView().controlSize(.small)
            } else if !offer.done {
                Button {
                    if offer.kind == .link { onUnsubscribe() } else { asking = true }
                } label: {
                    Text(ui: "Unsubscribe")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("message.unsubscribe")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.secondaryText.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.unsubscribeBanner")
        .confirmationDialog(
            Text(ui: "Unsubscribe from \(offer.list)?"), isPresented: $asking, titleVisibility: .visible
        ) {
            Button { onUnsubscribe() } label: { Text(ui: "Unsubscribe") }
            Button(role: .cancel) {} label: { Text(ui: "Cancel") }
        } message: {
            if offer.kind == .oneClick {
                Text(ui: "Outwright tells the list's server you want no more mail.")
            } else {
                Text(ui: "Outwright sends an unsubscribe message from your account.")
            }
        }
    }

    @ViewBuilder private var words: some View {
        switch state {
        case .working:
            Text(ui: "Unsubscribing…")
        case .failed(let reason?):
            Text(ui: "Couldn't unsubscribe: \(reason)")
        case .failed(nil):
            Text(ui: "Couldn't unsubscribe.")
        case nil:
            if offer.done {
                Text(ui: "You unsubscribed from \(offer.list).")
            } else {
                Text(ui: "This message is from a mailing list.")
            }
        }
    }
}
