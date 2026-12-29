// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The first run's welcome: the address and Continue, with one quiet link for an owner who has Outwright
/// already. The keyboard waits for a tap on the field.
extension AddAccountView {
    var welcome: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let notice = app.modules.firstRunRestore?.firstRunNotice() {
                    VStack(alignment: .leading, spacing: 8) { notice }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                AppIconImage(size: typesAddress ? 48 : 72)
                    .padding(.top, typesAddress ? 0 : 24)
                VStack(spacing: 4) {
                    Text(ui: "Welcome to Outwright")
                        .font(.title.weight(.bold))
                    Text(ui: "Mail, calendar and contacts")
                        .foregroundStyle(Theme.secondaryText)
                }
                .multilineTextAlignment(.center)
                addressField
                    .textFieldStyle(.plain)
                    .padding(12)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    .submitLabel(.go)
                    .onSubmit(lookUpFromKeyboard)
                    .padding(.top, 8)
                welcomeContinue
                FirstRunBringLink(app: app)
                    .padding(.top, 8)
                ForEach(app.modules.providers.compactMap(\.welcomeLine), id: \.self) { line in
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(.top, 16)
                }
            }
            .padding(24)
            .frame(maxWidth: 420)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
    }

    private var welcomeContinue: some View {
        Button { lookUp() } label: {
            Group {
                if isBusy {
                    ProgressView()
                } else {
                    Text(ui: "Continue")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!canContinue)
        .accessibilityIdentifier("addAccount.continue")
    }
}
