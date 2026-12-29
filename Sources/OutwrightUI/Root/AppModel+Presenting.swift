// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

extension AppModel {
    /// Opens the editor for a new contact.
    public func showNewContact() {
        contactEditor = ContactEditorRequest()
    }

    /// A sheet where the owner may have work under way is in front.
    var holdsWork: Bool {
        composeRequest != nil || contactEditor != nil || eventEditor != nil || quickEvent != nil
            || (isSearching && !searchInColumns)
            || isShowingSettings || isAddingAccount || setup.setupFileToOpen != nil || setup.isBringingSetup
    }

    /// A sheet other than an event's details is in front.
    var isPresenting: Bool {
        holdsWork || personToShow != nil || isShowingHelp || usage.whatsNew != nil || usage.launchPrompt != nil
            || !openLocalSheets.isEmpty
    }
}
