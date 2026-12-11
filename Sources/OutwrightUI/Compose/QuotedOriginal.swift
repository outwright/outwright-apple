// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

extension ComposeQuote {
    /// What is shown under the editor.
    var shown: String {
        header.joined(separator: "\n") + "\n\n" + text
    }
}

/// The quoted original under the editor: folded to one line, opened to read it.
struct QuotedOriginalView: View {
    let quote: ComposeQuote
    @State private var isOpen = false
    @ScaledMetric(relativeTo: .body) private var openHeight: CGFloat = 220

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            Button {
                withAnimation(.snappy) { isOpen.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isOpen ? Icons.unfolded : Icons.folded)
                        .font(.footnote.weight(.semibold))
                    Text(ui: isOpen ? "Hide the original" : "Show the original")
                        .font(.subheadline)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 20)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("compose.original")
            if isOpen {
                ScrollView {
                    Text(verbatim: String(quote.shown.prefix(200_000)))
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(Theme.separator).frame(width: 3)
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 12)
                }
                .frame(maxHeight: openHeight)
            }
        }
    }
}
