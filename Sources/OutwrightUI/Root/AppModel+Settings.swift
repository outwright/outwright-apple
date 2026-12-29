// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Settings, opened at the list or at one account.
extension AppModel {
    /// Every account is turned off on this device: there are some, none of them on.
    public var everyAccountOff: Bool {
        engineAccountsRead && engineAccounts.isEmpty && !heldAccounts.isEmpty
    }

    /// Opens settings at the list of accounts.
    public func showSettings() {
        showSettings(account: nil)
    }

    /// Opens settings at one account (the drawer's gear, with the account in view), or at the list when
    /// nil; with `address`, at that extra address of the account's (a banner about it). Where there are
    /// windows (the Mac) Settings is a window of its own, never a sheet; a sheet already open goes there.
    public func showSettings(account: String?, address: String? = nil) {
        settingsPlace = account.flatMap { id in
            heldAccounts.contains { $0.id == id } ? SettingsPlace(account: id, address: address) : nil
        }
        if capabilities.windows {
            settingsWindowRequests &+= 1
        } else {
            isShowingSettings = true
            settingsSheetRequests &+= 1
        }
    }

    /// Where the Settings window was asked to open, taken by the window as it opens: Settings opened
    /// another way afterwards (⌘,) opens where the owner left it.
    public func takeSettingsPlace() -> SettingsPlace? {
        defer { settingsPlace = nil }
        return settingsPlace
    }

    /// The account whose settings open over the list when settings opens; nil opens the list.
    public var settingsAccount: String? { settingsPlace?.account }
    /// The extra address of that account whose page opens over it; nil opens the account's own.
    public var settingsAddress: String? { settingsPlace?.address }
}

extension AppModel {
    /// Opens Bring my setup from another device (a message encrypted to a key that is on another
    /// device): settings and help close for it. Where there are windows (the Mac) its sheet is on the
    /// main window, which is asked for, so it shows in front whichever window asked, and opens if it
    /// was closed.
    public func bringSetup() {
        isShowingSettings = false
        isShowingHelp = false
        setup.isBringingSetup = true
        if capabilities.windows { mainWindowRequests &+= 1 }
    }
}

/// Where settings opens: an account's page, or one of its extra addresses' over it.
public struct SettingsPlace: Sendable, Equatable {
    public var account: String
    public var address: String?
}

extension AppModel {
    /// The engine's id of the account new mail is from when none is in view (Settings › Default
    /// account); nil until chosen, or when that account is gone. An id kept in capitals before is
    /// the same account's.
    public var defaultAccountID: String? {
        guard let kept = UserDefaults.standard.string(forKey: SettingsKeys.defaultAccount) else { return nil }
        return engineAccounts.first { $0.id.caseInsensitiveCompare(kept) == .orderedSame }?.id
    }

    /// The default account as Settings' picker shows it: the one kept (an id kept in capitals before
    /// is the same account's), else the first until another is chosen or when it has been removed;
    /// "" with no account.
    func shownDefaultAccount(_ kept: String) -> String {
        let stored = engineAccounts.first { $0.id.caseInsensitiveCompare(kept) == .orderedSame }
        return (stored ?? engineAccounts.first)?.id ?? ""
    }
}
