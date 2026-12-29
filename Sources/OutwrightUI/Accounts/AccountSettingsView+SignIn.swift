// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// An OAuth account's sign-in: offered again, by its provider or on its own server's page, once it
/// is gone.
extension AccountSettingsView {
    @ViewBuilder var providerSignInSection: some View {
        if app.setup.needsSignInAgain(account.id) {
            let provider = app.setup.provider(of: account)
            Section {
                SignInAgainButton(app: app, account: account)
            } header: {
                if let provider { Text(provider.signInHeader) }
            } footer: {
                if let note = provider?.addNote {
                    Text(note)
                }
            }
        }
    }

    /// How the account signs in, for one whose servers offer a sign-in on their own page: a switch,
    /// on for that page (OAuth), off for a password. On runs the switch there; off asks for a
    /// password on a sheet, checked with the servers. While a switch runs, its progress.
    @ViewBuilder var signInChoiceSection: some View {
        Section {
            if app.isSigningIn(account.id) {
                LabeledContent {
                    ProgressView()
                } label: {
                    Text(ui: "Passwordless sign-in (OAuth)")
                }
                .accessibilityIdentifier("account.signInMethod.switching")
            } else {
                Toggle(isOn: Binding(
                    get: { signInMethod == .serversPage }, set: { choose($0 ? .serversPage : .password) }
                )) {
                    Text(ui: "Passwordless sign-in (OAuth)")
                }
                .accessibilityIdentifier("account.signInMethod")
            }
        } footer: {
            Text(
                ui: """
                    With your server's sign-in, each new device you add must sign in again. A password is \
                    copied to it with your other settings.
                    """)
        }
        .closesForQuit($isChoosingPassword)
        .sheet(isPresented: $isChoosingPassword) {
            PasswordSignInSheet(app: app, account: account).sheetSize(.form)
        }
    }

    /// The way the account signs in now.
    private var signInMethod: SignInMethod {
        stored?.signsInWithBrowser == true ? .serversPage : .password
    }

    private func choose(_ method: SignInMethod) {
        guard method != signInMethod else { return }
        switch method {
        case .serversPage: app.switchToServerSignIn(account)
        case .password: isChoosingPassword = true
        }
    }

    /// The account may choose how it signs in, its server's page or a password: its servers offer
    /// the page.
    static func offersSignInChoice(_ details: EngineAccountDetails?) -> Bool { details?.serverSignIn == true }

    /// Shown instead of the account's settings when this build lacks its provider.
    @ViewBuilder var unavailableSection: some View {
        Section {
            Text(ui: "Not available in this version of Outwright. The account is kept as it is.")
                .foregroundStyle(Theme.secondaryText)
        }
    }
}

/// How an account of the owner's own server signs in.
enum SignInMethod: Hashable {
    case serversPage, password
}

/// The password an account that signs in on its server's page signs in with instead: checked with
/// every server it uses, and kept only once they all take it.
struct PasswordSignInSheet: View {
    let app: AppModel
    let account: EngineAccount
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var isChecking = false
    @State private var failure: AccountSettingsView.PasswordResult?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(text: $password) { Text(ui: "Password") }
                        .textContentType(.password)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit { check() }
                        .accessibilityIdentifier("account.signInPassword")
                } footer: {
                    Text(
                        ui: """
                            Outwright checks the password with your server and then keeps it instead of the \
                            server sign-in.
                            """)
                }
            }
            .navigationTitle(Text(ui: "Sign in with a password"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text(ui: "Cancel") }
                        .disabled(isChecking)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isChecking {
                        ProgressView()
                    } else {
                        Button { check() } label: { Text(ui: "Sign in") }
                            .disabled(password.isEmpty)
                            .accessibilityIdentifier("account.signInPassword.signIn")
                    }
                }
            }
        }
        .interactiveDismissDisabled(isChecking)
        .onAppear { focused = true }
        .closesForQuit($failure)
        .alert(item: $failure) { result in
            switch result {
            case .unreachable: Alert(title: Text(ui: "Can't reach the server"))
            case .failed, .changed: Alert(title: Text(ui: "Your change was not saved"))
            case .refused: Alert(title: Text(ui: "The servers didn't accept the password. Nothing was changed."))
            }
        }
    }

    private func check() {
        guard !password.isEmpty, !isChecking else { return }
        isChecking = true
        let id = account.id
        Task {
            do throws(AccountSettingsError) {
                try await app.settings.signInWithPassword(password, for: id)
                password = ""
                isChecking = false
                dismiss()
            } catch {
                isChecking = false
                failure = AccountSettingsView.PasswordResult(failure: error)
            }
        }
    }
}
