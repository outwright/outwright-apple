// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// Drafts, opened from the Drafts button or a message that wasn't sent, and closed back to where it
/// was opened from.
extension AppModel {
    /// The Drafts of the account in view, or of the first account.
    public func openDrafts() {
        guard let account = engineAccountInView?.id ?? engineAccounts.first?.id else { return }
        openDrafts(ofEngine: account)
    }

    /// The account's Drafts, by the engine's id; Back goes to where it was opened from.
    func openDrafts(ofEngine account: String) {
        guard let drafts = folder(.drafts, of: account) else { return }
        let previous = isInDrafts ? scopeBeforeDrafts : scope
        open(drafts)
        scopeBeforeDrafts = previous
    }

    /// The account's folder of `kind` as the engine has it.
    func folder(_ kind: MailFolderKind, of account: String) -> String? {
        engineFolders.first { $0.account == account && $0.kind == kind }?.id
    }

    /// A Drafts folder is in view: the list offers a way back instead of Drafts and New mail.
    public var isInDrafts: Bool {
        folderInView?.kind == .drafts
    }

    /// Back from Drafts to where the Drafts button was pressed, else to that account's Inbox.
    public func closeDrafts() {
        if let previous = scopeBeforeDrafts {
            scope = previous
        } else if let account = folderInView?.account, let inbox = folder(.inbox, of: account) {
            scope = .folder(inbox)
        } else {
            scope = .allAccounts
        }
        scopeBeforeDrafts = nil
    }
}
