// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

extension AppModel {
    /// The modules' restore at the first run: brought back, the accounts are read again and its
    /// screen says so; nothing brought, Add account opens.
    func restoreAtFirstRun(_ restore: any FirstRunRestore) async {
        guard await restore.restore() else {
            let shown = firstRunRestoreShown
            firstRunRestore = nil
            firstRunRestoreShown = false
            // A screen that showed opens Add account once it has gone (`firstRunRestoreClosed`): one
            // screen can't come up while another goes.
            if !shown { showFirstRunIfNoAccount() }
            return
        }
        firstRunRestore = .restored
        firstRunRestoreShown = true
        await reloadEngineAccounts()
        await reloadEngineFolders()
    }

    /// How long the restore runs before its screen shows.
    static let firstRunRestoreShows = Duration.milliseconds(400)

    /// The restore's screen has gone: with still no account, Add account opens.
    func firstRunRestoreClosed() {
        firstRunRestoreShown = false
        showFirstRunIfNoAccount()
        openPending()
    }
}
