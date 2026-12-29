// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// Add account on the owner's own server: the name, password and user name, and the servers and
/// the DAV addresses, open when none was found, else behind "Server settings".
struct OwnServerFields: View {
    @Bindable var model: AddAccountModel
    @Binding var showsServers: Bool

    var body: some View {
        Section {
            LabeledField("Your name") {
                TextField(text: $model.name) { Text(verbatim: "") }
                    .accessibilityIdentifier("addAccount.name")
            }
            // A password comes first; the owner may choose the server's own page instead.
            if model.offersServersPage {
                Toggle(isOn: $model.prefersServersPage) { Text(ui: "Sign in on your server's page instead") }
                    .accessibilityIdentifier("addAccount.useServersPage")
            }
            // A server that signs in on its own page asks for no password, and names the user itself.
            if !model.usesBrowser {
                LabeledField("Password") {
                    SecureField(text: $model.password) { Text(verbatim: "") }
                        .textContentType(.password)
                        .accessibilityIdentifier("addAccount.password")
                }
                LabeledField("User name") {
                    TextField(text: $model.user) { Text(verbatim: "") }
                        .emailEntry()
                        .accessibilityIdentifier("addAccount.user")
                }
            }
        } footer: {
            if !model.usesBrowser {
                Text(ui: "The password is checked with both servers and kept in the keychain only when both accept it.")
            }
        }
        if model.discoveryFailed {
            Section { serverRows }
        } else {
            Section {
                DisclosureGroup(isExpanded: $showsServers) {
                    serverRows
                } label: {
                    Text(ui: "Server settings")
                }
                .accessibilityIdentifier("addAccount.serverSettings")
            }
        }
    }

    /// The servers and the DAV addresses: shown open when none was found, else behind "Server settings".
    @ViewBuilder private var serverRows: some View {
        ServerGroup(title: "Incoming mail (IMAP)")
        EndpointRows(endpoint: $model.imap, defaultPort: 993, id: "imap")
        ServerGroup(title: "Outgoing mail (SMTP)")
        EndpointRows(endpoint: $model.smtp, defaultPort: 465, id: "smtp")
        ServerGroup(title: "Calendar")
        Toggle(isOn: $model.calendarOn) { Text(ui: "Sync calendar") }
            .accessibilityIdentifier("addAccount.calendarOn")
        if model.calendarOn {
            TextField(text: $model.calDAV) { Text(ui: "CalDAV address") }
                .emailEntry()
                .accessibilityIdentifier("addAccount.calDAV")
        }
        ServerGroup(title: "Contacts")
        Toggle(isOn: $model.contactsOn) { Text(ui: "Sync contacts") }
            .accessibilityIdentifier("addAccount.contactsOn")
        if model.contactsOn {
            TextField(text: $model.cardDAV) { Text(ui: "CardDAV address") }
                .emailEntry()
                .accessibilityIdentifier("addAccount.cardDAV")
        }
    }
}
