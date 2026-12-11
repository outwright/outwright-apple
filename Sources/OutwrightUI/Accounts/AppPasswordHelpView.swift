// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The button under an app password field that opens the provider's step-by-step help on a sheet.
struct AppPasswordHelpButton: View {
    let help: AppPasswordHelp
    @State private var isShown = false

    var body: some View {
        Button(help.buttonTitle) { isShown = true }
            .accessibilityIdentifier("appPassword.help")
            .sheet(isPresented: $isShown) {
                AppPasswordHelpView(help: help).sheetSize(.card)
            }
    }
}

/// How to make an app password at the provider: numbered steps, each with a link straight to the
/// provider's page for it.
struct AppPasswordHelpView: View {
    @Environment(\.dismiss) private var dismiss
    let help: AppPasswordHelp

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(Array(help.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(verbatim: "\(index + 1).")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: step.text)
                                if let title = step.linkTitle, let page = step.page {
                                    Link(title, destination: page)
                                        .accessibilityIdentifier("appPassword.help.link\(index + 1)")
                                }
                            }
                        }
                    }
                } footer: {
                    if let footnote = help.footnote { Text(verbatim: footnote) }
                }
            }
            .navigationTitle(Text(verbatim: help.title))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text(ui: "Done") }
                }
            }
        }
    }
}
