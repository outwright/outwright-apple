// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// What a closed part of the handover reads with: the accounts carried (by the store's id and
/// address), where its files are, and the keychain.
public struct OldSetupContext: Sendable {
    public struct Account: Sendable, Equatable {
        /// The account's UUID as the Swift engine kept it.
        public var id: String
        public var email: String

        public init(id: String, email: String) {
            self.id = id
            self.email = email
        }
    }

    public var accounts: [Account]
    /// Where the Swift engine's modules kept their files (`openpgp.sqlite`, `smime.sqlite`).
    public var applicationSupport: URL
    public var keychain: any OldKeychain

    public init(accounts: [Account], applicationSupport: URL, keychain: any OldKeychain) {
        self.accounts = accounts
        self.applicationSupport = applicationSupport
        self.keychain = keychain
    }
}

/// A part of the setup file a closed module of the Swift engine kept (OpenPGP's keys, S/MIME's
/// certificates): written as that module's setup part wrote it.
public protocol OldSetupPart: Sendable {
    var name: String { get }
    var version: Int { get }
    var title: String { get }
    /// What its keychain items' names begin with under `OldKeychainServices.engine` (one of
    /// `OldKeychainServices.partPrefixes`): removed with the old store once the part was handed.
    var keychainPrefix: String { get }
    /// The part's JSON. A keychain that will not answer is `.locked`, a file that will not read
    /// `.unreadable`; a part with nothing on this phone is its empty JSON.
    func export(_ context: OldSetupContext) throws(HandoverError) -> Data
    /// The part's files, removed with the old store.
    func files(in applicationSupport: URL) -> [URL]
    /// Its keychain items it does not carry (a secret out of shape), read as `export` reads them:
    /// kept when the old store is removed, so a secret the engine never got is not lost.
    func uncarriedItems(in applicationSupport: URL, keychain: any OldKeychain) throws(HandoverError) -> Set<String>
}

extension OldSetupPart {
    public func uncarriedItems(
        in applicationSupport: URL, keychain: any OldKeychain
    ) throws(HandoverError) -> Set<String> {
        []
    }

    /// A SQLite file, its rollback journal, and its WAL and index.
    public static func sqliteFiles(_ file: URL) -> [URL] {
        ["", "-journal", "-wal", "-shm"].map { URL(fileURLWithPath: file.path + $0) }
    }
}

/// JSON as the Swift engine's setup parts wrote it: keys sorted.
enum OldJSON {
    static func encode(_ value: some Encodable) throws(HandoverError) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do { return try encoder.encode(value) } catch { throw .unreadable }
    }
}

/// The accounts part, version 1, as `AccountsSetupPart` wrote it: each account as the Swift
/// model encoded it, with its password or its refresh token and the client id it was issued to,
/// and whether its Notifications switch was on (local notices or push).
enum OldAccountsPart {
    struct Content: Encodable {
        var accounts: [Entry]
    }

    struct Entry: Encodable {
        var account: Account
        var password: String?
        var refreshToken: String?
        var clientID: String?
        var notifies: Bool?
    }

    struct RawID: Encodable {
        var raw: String
    }

    /// `Account` as the Swift model encoded it.
    struct Account: Encodable {
        var id: RawID
        var displayName: String
        var email: String
        var colorIndex: Int
        var imap: OldEndpoint
        var smtp: OldEndpoint
        var user: String
        var signature: String
        var sortOrder: Int
        var cardDAV: String?
        var cardDAVUnconfirmed: String?
        var savesContactsToPhone: Bool
        var cardDAVOff: Bool
        var calDAV: String?
        var calDAVUnconfirmed: String?
        var calDAVOff: Bool
        var auth: String
        var provider: String
        var calendarVia: String
        var contactsVia: String
    }

    /// The suffix of a refresh token's keychain item, a name kept from before providers.
    static let refreshSuffix = ".microsoft-refresh"

    static func export(
        _ accounts: [OldAccount], notifying: Set<String>, keychain: any OldKeychain, clientIDs: [String: String]
    ) throws(HandoverError) -> Data {
        var entries: [Entry] = []
        for old in accounts {
            var entry = Entry(account: account(old), notifies: notifying.contains(old.id.uppercased()))
            if old.auth == "oauth" {
                entry.refreshToken = try keychain.text(
                    service: OldKeychainServices.engine, account: old.id + refreshSuffix)
                entry.clientID = entry.refreshToken == nil ? nil : clientIDs[old.provider]
            } else {
                entry.password = try keychain.text(service: OldKeychainServices.engine, account: old.id)
            }
            entries.append(entry)
        }
        return try OldJSON.encode(Content(accounts: entries))
    }

    static func account(_ old: OldAccount) -> Account {
        Account(
            id: RawID(raw: old.id), displayName: old.displayName, email: old.email, colorIndex: old.colorIndex,
            imap: old.imap, smtp: old.smtp, user: old.user, signature: old.signature, sortOrder: old.sortOrder,
            cardDAV: old.cardDAV, cardDAVUnconfirmed: old.cardDAVUnconfirmed,
            savesContactsToPhone: old.savesContactsToPhone, cardDAVOff: old.cardDAVOff, calDAV: old.calDAV,
            calDAVUnconfirmed: old.calDAVUnconfirmed, calDAVOff: old.calDAVOff, auth: old.auth,
            provider: old.provider, calendarVia: old.calendarVia, contactsVia: old.contactsVia)
    }
}

/// The subscriptions part, version 1, as `SubscriptionsSetupPart` wrote it: each subscribed
/// calendar with its address; one whose address is not in the keychain is of no use and left out.
enum OldSubscriptionsPart {
    struct Content: Encodable {
        var calendars: [Entry]
    }

    struct Entry: Encodable {
        var key: String
        var name: String
        var color: Int
        var address: String
    }

    static func export(_ subscriptions: [OldSubscription], keychain: any OldKeychain) throws(HandoverError) -> Data {
        var entries: [Entry] = []
        for subscription in subscriptions {
            let item = "subscription." + subscription.key
            guard let address = try keychain.text(service: OldKeychainServices.engine, account: item) else { continue }
            entries.append(
                Entry(key: subscription.key, name: subscription.name, color: subscription.color, address: address))
        }
        return try OldJSON.encode(Content(calendars: entries))
    }
}
