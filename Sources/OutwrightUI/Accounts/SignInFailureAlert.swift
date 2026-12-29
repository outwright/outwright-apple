// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// A sign-in started over a root that failed (`AppModel.signInFailure`): what to tell the owner,
/// and whether it was a password account's switch to its server's sign-in, which leaves the
/// account signed in with its password.
public struct SignInFailure: Equatable, Sendable {
    public var text: String
    public var isSwitch: Bool

    public init(text: String, isSwitch: Bool) {
        self.text = text
        self.isSwitch = isSwitch
    }
}

/// The failed sign-in told over a root, on the iPhone, the iPad and the Mac alike.
struct SignInFailureAlert: ViewModifier {
    @Bindable var app: AppModel

    func body(content: Content) -> some View {
        content
            .alert(
                app.signInFailure?.isSwitch == true ? Text(ui: "Couldn't switch sign-in") : Text(ui: "Not signed in"),
                isPresented: .constant(app.signInFailure != nil), presenting: app.signInFailure
            ) { _ in
                Button { app.signInFailure = nil } label: { Text(ui: "OK") }
            } message: { failure in
                Text(failure.text)
            }
    }
}

extension View {
    /// The failed sign-in, asked over this root (`SignInFailureAlert`).
    func signInFailureAlert(_ app: AppModel) -> some View { modifier(SignInFailureAlert(app: app)) }
}
