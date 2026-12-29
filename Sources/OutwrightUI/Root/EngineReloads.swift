// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

extension AppModel {
    /// Every account's folders as the engine has them; nil when it did not answer, or a later
    /// read overtook this one.
    func readFolders() async -> [MailFolder]? {
        let read = reloads.foldersRead()
        guard let folders = await onEngine({ client throws(ClientError) in try await client.folders() }) else {
            return nil
        }
        return reloads.folders(folders, of: read)
    }

    /// The engine's accounts and those being removed; nil when it did not answer, or a later read
    /// overtook this one.
    func readAccounts() async -> (accounts: [EngineAccount], leaving: [EngineLeavingAccount])? {
        let read = reloads.accountsRead()
        guard let list = await onEngine({ client throws(ClientError) in try await client.accountList() }) else {
            return nil
        }
        guard let accounts = reloads.accounts(list.accounts, of: read) else { return nil }
        return (accounts, list.leaving)
    }
}

/// The app's reads of every account's folders and of the accounts, and the broadcasts that overtake
/// them. Each read is numbered, so an answer a later read overtook is dropped; a folder's unread
/// count or an account's sync a broadcast told while a read was on its way is newer than the read's
/// answer, and is kept over it.
struct EngineReloads {
    /// A read under way: its number, and how many broadcasts were told when it started.
    struct Read {
        fileprivate var number: Int
        fileprivate var told: Int
    }

    private struct Told<Value> {
        var value: Value
        var number: Int
    }

    private var folderReads = 0
    private var accountReads = 0
    private var told = 0
    /// What broadcasts told, by folder and by account; one entry each, the newest.
    private var unread: [String: Told<Int>] = [:]
    private var sync: [String: Told<AccountSync>] = [:]

    /// A read of the folders starts.
    mutating func foldersRead() -> Read {
        folderReads &+= 1
        return Read(number: folderReads, told: told)
    }

    /// A read of the accounts starts.
    mutating func accountsRead() -> Read {
        accountReads &+= 1
        return Read(number: accountReads, told: told)
    }

    /// A `mail` broadcast told the folder's unread count.
    mutating func toldUnread(_ count: Int, folder: String) {
        told &+= 1
        unread[folder] = Told(value: count, number: told)
    }

    /// A `sync` broadcast told the account's sync.
    mutating func toldSync(_ state: AccountSync, account: String) {
        told &+= 1
        sync[account] = Told(value: state, number: told)
    }

    /// The folders `read` answered with, the unread counts told since it started kept; nil when a
    /// later read overtook it.
    mutating func folders(_ folders: [MailFolder], of read: Read) -> [MailFolder]? {
        guard read.number == folderReads else { return nil }
        unread = unread.filter { $0.value.number > read.told }
        return folders.map { folder in
            var folder = folder
            if let newer = unread[folder.id] { folder.unread = newer.value }
            return folder
        }
    }

    /// The accounts `read` answered with, the syncs told since it started kept; nil when a later
    /// read overtook it.
    mutating func accounts(_ accounts: [EngineAccount], of read: Read) -> [EngineAccount]? {
        guard read.number == accountReads else { return nil }
        sync = sync.filter { $0.value.number > read.told }
        return accounts.map { account in
            var account = account
            if let newer = sync[account.id] { account.sync = newer.value }
            return account
        }
    }
}
