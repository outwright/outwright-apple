// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// What a field takes, for the keyboard.
enum Entry {
    case phone, email

    /// What a row of this kind is, shown where it has no label.
    var name: String {
        switch self {
        case .phone: L10n.string("Phone")
        case .email: L10n.string("Email")
        }
    }
}

/// What the editor says: why a contact was not saved, and a row's label.
extension ContactEditorView {
    static func message(_ error: ContactEditError) -> String {
        switch error {
        case .noBook: L10n.string("There is no address book to save the contact in.")
        case .empty: L10n.string("Add a name, organization, phone number or email address.")
        case .notSaved: L10n.string("The contact couldn't be saved. Try again.")
        }
    }

    /// The label as shown: the usual ones in the app's language, any other as it was written, and
    /// none as `none`, what the row is (Phone, Email, Address).
    static func title(_ label: String, none: String = "") -> String {
        switch label.lowercased() {
        case "mobile", "cell": L10n.string("Mobile")
        case "work": L10n.string("Work")
        case "home": L10n.string("Home")
        case "other": L10n.string("Other")
        case "": none
        default: label
        }
    }
}
