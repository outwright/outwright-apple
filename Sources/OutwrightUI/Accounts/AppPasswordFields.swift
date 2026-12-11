// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// Add account for a provider's account that signs in with an app password: the name and the app
/// password, with the provider's word on where to make one; its servers are the engine's, never
/// shown.
struct AppPasswordFields: View {
    @Bindable var model: AddAccountModel
    /// The app password: the form's own, or an offered provider's step's (`providerPassword`).
    @Binding var password: String
    let help: AppPasswordSignIn

    var body: some View {
        Section {
            LabeledField("Your name") {
                TextField(text: $model.name) { Text(verbatim: "") }
                    .accessibilityIdentifier("addAccount.name")
            }
            LabeledField(verbatim: help.fieldTitle) {
                SecureField(text: $password) { Text(verbatim: "") }
                    .textContentType(.password)
                    .accessibilityIdentifier("addAccount.password")
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(help.note)
                Link(help.linkTitle, destination: help.page)
                    .accessibilityIdentifier("addAccount.appPasswordPage")
                if let steps = help.help { AppPasswordHelpButton(help: steps) }
            }
        }
    }
}
