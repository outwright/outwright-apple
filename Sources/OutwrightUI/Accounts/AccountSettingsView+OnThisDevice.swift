// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// The account on this device or off here: off, it leaves every screen but Settings, and its other
/// devices keep it.
struct OnThisDeviceSection: View {
    let app: AppModel
    let account: EngineAccount
    /// Why the account could not be turned off on this device, or on again.
    @State private var offRefusal: AccountSettingsError?

    var body: some View {
        Section {
            Toggle(
                isOn: Binding(
                    get: { !account.off },
                    set: { isOn in
                        Task {
                            do throws(AccountSettingsError) {
                                try await app.settings.setAccountOff(account.id, off: !isOn)
                            } catch {
                                offRefusal = error
                            }
                        }
                    })
            ) {
                Text(ui: "Use on this device")
            }
            .accessibilityIdentifier("account.onThisDevice")
        } footer: {
            // swiftlint:disable:next line_length
            Text(ui: "Off, this account's mail, calendars and contacts are not synced or shown on this device. Your other devices keep it, and nothing is removed.")
        }
        .offRefusal($offRefusal)
    }
}

extension View {
    /// Says why the account could not be turned off on this device, or on again.
    func offRefusal(_ refusal: Binding<AccountSettingsError?>) -> some View {
        alert(
            refusal.wrappedValue == .unsentWork
                // swiftlint:disable:next line_length
                ? Text(ui: "This account has changes that haven't reached the server yet. Turn it off once they're sent.")
                : Text(ui: "Your change was not saved"),
            isPresented: Binding(get: { refusal.wrappedValue != nil }, set: { if !$0 { refusal.wrappedValue = nil } })
        ) {
            Button { refusal.wrappedValue = nil } label: { Text(ui: "OK") }
        }
    }
}
