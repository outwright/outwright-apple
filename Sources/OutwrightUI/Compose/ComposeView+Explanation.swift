// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

extension ComposeView {
    static func explanation(_ error: ComposeError) -> LocalizedStringKey {
        switch error {
        case .noRecipients: "Add at least one recipient."
        case .noDraftsFolder: "The account's folders have not been read yet. Refresh and try again."
        case .tooLarge: "The message is too large."
        case .notWritable: "The message could not be written. Check its recipients."
        case .store: LocalizedStringKey(DeviceKind.naming("The message could not be saved on this phone."))
        // #240 text: not confirmed
        case .notConfirmed: LocalizedStringKey(DeviceKind.naming("The message could not be saved on this phone."))
        case .notAnAddress(let entry): "\"\(entry)\" is not an email address."
        case .needsProtectionChoice: "Some recipients can't receive encrypted mail."
        case .protectionUnavailable: "This message can't be encrypted from this account yet."
        case .alreadySending: "The message is already being sent."
        }
    }
}
