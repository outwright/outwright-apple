// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import SwiftUI

/// A tapped link: its real address first, opened only on the owner's say-so and only for
/// http, https, mailto and tel.
struct LinkConfirmation: View {
    let url: URL
    /// The link is in a message marked phishing: the sheet warns first.
    var phishing = false
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(ui: "Open this link?").font(.title2.bold())
            if phishing {
                Label {
                    Text(ui: "This message may be phishing.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(Theme.warning)
            }
            // Where it goes, on a line of its own: a long address or a name before an @ never hides it.
            if let host = Self.host(of: url) {
                Text(ui: "Goes to \(host)")
                    .font(.headline)
                    .lineLimit(2)
                    .accessibilityIdentifier("link.host")
            }
            Text(verbatim: url.absoluteString)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .lineLimit(8)
            if !LinkPolicy.isOpenable(url) {
                Text(ui: "Outwright doesn't open this kind of link.")
                    .foregroundStyle(Theme.delete)
            }
            Spacer()
            HStack {
                Button { dismiss() } label: { Text(ui: "Cancel").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                if LinkPolicy.isOpenable(url) {
                    Button {
                        openURL(url)
                        dismiss()
                    } label: {
                        Text(ui: "Open").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
        }
        .padding(24)
    }
}

extension LinkConfirmation {
    /// Where a web link goes, as the sheet names it on a line of its own: the host alone, lower
    /// case and without bidi controls, so neither a long address nor a name put before an `@`
    /// hides it. Nil for a link with no host (mailto, tel).
    static func host(of url: URL) -> String? {
        guard let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        return host.lowercased().withoutBidiControls
    }
}
