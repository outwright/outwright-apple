// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// The account's contacts: on or off, an address found outside the domain to say yes or no to, and the
/// copy in the iPhone's Contacts. The CardDAV address itself is under Server settings.
extension AccountSettingsView {
    /// A Graph account's contacts come through Graph: no CardDAV address, only the phone copy.
    @ViewBuilder var contactsSection: some View {
        if viaCardDAV || app.phoneExport != nil {
            contactsForm
        }
    }

    /// The account's contacts come over CardDAV (not Graph).
    private var viaCardDAV: Bool { stored?.contacts.via == "cardDAV" }

    @ViewBuilder private var contactsForm: some View {
        Section {
            if viaCardDAV {
                Toggle(isOn: contactsOn) { Text(ui: "Sync contacts") }
                    .accessibilityIdentifier("account.contactsOn")
            }
            if viaCardDAV, stored?.contacts.isOff == false, let parked = stored?.contacts.waiting {
                Text(ui: "The contacts are at \(Self.host(of: parked)), not at \(ownDomain).")
                Button {
                    answerContactsAddress(yes: true)
                } label: {
                    Text(ui: "Allow")
                }
                .accessibilityIdentifier("account.confirmCardDAV")
                Button(role: .destructive) {
                    answerContactsAddress(yes: false)
                } label: {
                    Text(ui: "Don't use")
                }
                .accessibilityIdentifier("account.declineCardDAV")
            }
            if app.phoneExport != nil {
                Toggle(isOn: savesToPhone) { Text(uiNamingDevice: "Save contacts to iPhone") }
                    .disabled(isChangingPhoneCopy)
                    .onAppear { savesToPhoneShown = app.savesContactsToPhone(account.address) }
                    .accessibilityIdentifier("account.savesContactsToPhone")
            }
        } header: {
            Text(ui: "Contacts")
        } footer: {
            Text(
                uiNamingDevice: """
                    Saving to iPhone puts a copy of this account's contacts in the Contacts app, so calls \
                    show who is calling. Turning it off removes that copy.
                    """)
        }
        .closesForQuit($isConfirmingCardDAVOff)
        .confirmationDialog(
            Text(ui: "\(unsentContacts) contact changes that haven't reached the server will be lost."),
            isPresented: $isConfirmingCardDAVOff, titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                switchContacts(on: false, confirmed: true)
            } label: {
                Text(ui: "Turn off contacts")
            }
            Button(role: .cancel) {} label: {
                Text(ui: "Cancel")
            }
        }
        // On the section: a second alert on the form beside the others would never show.
        .closesForQuit($contactsResult)
        .alert(item: $contactsResult) { result in
            switch result {
            case .denied:
                Alert(
                    title: Text(ui: "Outwright has no access to Contacts."),
                    message: Text(ui: "You can give it in the Settings app, under Outwright."))
            case .phoneFailed: Alert(title: Text(uiNamingDevice: "The iPhone's Contacts didn't take the change."))
            case .notSaved: Alert(title: Text(uiNamingDevice: "The change couldn't be saved on this phone."))
            }
        }
    }

    private var savesToPhone: Binding<Bool> {
        Binding { savesToPhoneShown } set: { isOn in
            isChangingPhoneCopy = true
            Task {
                savesToPhoneShown = isOn
                do throws(AccountSettingsError) {
                    try await app.settings.setSavesContactsToPhone(isOn, for: account.id)
                } catch {
                    switch error {
                    case .contactsDenied: contactsResult = .denied
                    case .phoneContacts: contactsResult = .phoneFailed
                    default: contactsResult = .notSaved
                    }
                }
                savesToPhoneShown = app.savesContactsToPhone(account.address)
                isChangingPhoneCopy = false
            }
        }
    }

    /// The owner's yes (used from the next sync, which follows at once) or no to the address found
    /// outside the domain.
    private func answerContactsAddress(yes: Bool) {
        Task {
            let kept = await app.settings.answerFoundDAVAddress(.contacts, yes: yes, for: account.id)
            if !kept { contactsResult = .notSaved }
        }
    }

    /// The contacts switch: off with unsent contact changes asks first.
    private var contactsOn: Binding<Bool> {
        Binding { stored?.contacts.isOff == false } set: { isOn in switchContacts(on: isOn) }
    }

    /// Turns the contacts on (synced at once, their address looked for when they have none) or off;
    /// `confirmed` is the owner's yes to losing unsent changes.
    private func switchContacts(on isOn: Bool, confirmed: Bool = false) {
        Task {
            switch await app.settings.switchDAV(.contacts, on: isOn, for: account.id, confirmed: confirmed) {
            case .done: break
            case .asks(let unsent):
                unsentContacts = unsent
                isConfirmingCardDAVOff = true
            case .notSaved: contactsResult = .notSaved
            }
        }
    }
}
