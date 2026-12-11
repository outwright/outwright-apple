// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// "Sign in again" for an account that signs in in the browser whose sign-in is gone: the engine
/// signs it in again with its provider (`accounts.signin`), as when adding it; on success its sync
/// resumes. Not shown when the build lacks the provider.
struct SignInAgainButton: View {
    let app: AppModel
    let account: EngineAccount
    @State private var isSigningIn = false
    @State private var failure: String?

    var body: some View {
        if app.setup.provider(of: account) != nil {
            Group {
                if isSigningIn {
                    ProgressView()
                } else {
                    Button { signIn() } label: { Text(ui: "Sign in again") }
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("problem.signInAgain")
                }
            }
            .closesForQuit { failure = nil }
            .alert(
                Text(ui: "Not signed in"), isPresented: .constant(failure != nil), presenting: failure
            ) { _ in
                Button { failure = nil } label: { Text(ui: "OK") }
            } message: { text in
                Text(text)
            }
        }
    }

    private func signIn() {
        isSigningIn = true
        Task {
            defer { isSigningIn = false }
            do throws(ProviderSignInError) {
                _ = try await app.setup.signIn(email: account.address, provider: account.provider)
            } catch {
                if case let .failed(text) = error { failure = text }
                return
            }
            await app.refresh()
        }
    }
}
