// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

extension ThreadModel: PendingMailWatcher {
    func pendingMailChanged() {
        refreshRows()
    }
}

extension ThreadModel: MailListener {
    /// The engine changed mail of the conversation: its rows are read again.
    func mailChanged(_ change: MailBroadcast) {
        let shown = Set(items.map(\.id))
        let threads = Set(items.map(\.row.thread))
        guard !shown.isDisjoint(with: change.messages) || !threads.isDisjoint(with: change.threads) else { return }
        refreshRows()
    }

    func foldersChanged(account: String) {}

    /// The engine answers again (back from the background): what changed meanwhile shows.
    func engineStarted() {
        refreshRows()
    }
}
