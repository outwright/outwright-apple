// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import GRDB

/// An account as the Swift engine's store kept it (its `account` table), frozen: what the setup
/// file's accounts part carries of it.
struct OldAccount: Sendable, Equatable {
    /// The account's UUID in the Swift model's form (upper case).
    var id: String
    /// The id as the store's rows name it.
    var storedID: String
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

struct OldEndpoint: Codable, Sendable, Equatable {
    var host: String
    var port: Int
    var security: String
}

/// A favourite folder: its account's id as the engine has it (lower case) and its path.
public struct OldFavorite: Sendable, Equatable, Codable {
    public var account: String
    public var path: String

    public init(account: String, path: String) {
        self.account = account
        self.path = path
    }
}

/// Where a sender's mail always goes.
public enum OldFocus: String, Sendable, Equatable, Codable {
    case focused, other
}

/// Where a calendar is: its account (nil for a subscribed one) and the address its server gave it.
struct OldCalendarPlace: Sendable, Equatable {
    var account: String?
    var href: String
}

/// A subscribed calendar as the store kept it; its address is in the keychain under `key`.
struct OldSubscription: Sendable, Equatable {
    var key: String
    var name: String
    var color: Int
}

/// The Swift engine's mail store, read and never written: only what the handover carries, from
/// whatever version of the schema the phone last ran (a table it never got is empty).
struct OldStore {
    private let queue: DatabaseQueue

    init(path: URL) throws(HandoverError) {
        // Not read-only: a store in WAL mode left without its shared-memory index needs to make
        // one to be read. Nothing is written.
        var config = Configuration()
        config.busyMode = .timeout(10)
        do { queue = try DatabaseQueue(path: path.path, configuration: config) } catch { throw .unreadable }
    }

    private func read<T>(_ body: (Database) throws -> T) throws(HandoverError) -> T {
        do { return try queue.read(body) } catch { throw .unreadable }
    }

    private static func has(_ table: String, _ database: Database) throws -> Bool {
        try Bool.fetchOne(
            database, sql: "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", arguments: [table])
            ?? false
    }

    /// Every account, in the store's order (by its sort order, then its address); a row without a
    /// UUID is passed over, as the store did.
    func accounts() throws(HandoverError) -> [OldAccount] {
        try read { database in
            try Row.fetchAll(database, sql: "SELECT * FROM account ORDER BY sortOrder, email").compactMap(Self.account)
        }
    }

    private static func account(_ row: Row) -> OldAccount? {
        // As the Swift model read it: a UUID, written back in its own (upper-case) form.
        guard let stored = row.oldText("id"), let id = UUID(uuidString: stored)?.uuidString else { return nil }
        let text = { (column: String) in row.oldText(column) ?? "" }
        let flag = { (column: String) in row.oldFlag(column) ?? false }
        let number = { (column: String) in row.oldInteger(column) ?? 0 }
        let port = { (column: String) in min(max(number(column), 0), 65_535) }
        let provider = text("provider")
        let auth = text("auth")
        return OldAccount(
            id: id, storedID: stored, displayName: text("displayName"), email: text("email"),
            colorIndex: number("colorIndex"),
            imap: OldEndpoint(host: text("imapHost"), port: port("imapPort"), security: text("imapSecurity")),
            smtp: OldEndpoint(host: text("smtpHost"), port: port("smtpPort"), security: text("smtpSecurity")),
            user: text("user"), signature: text("signature"), sortOrder: number("sortOrder"),
            cardDAV: row.oldText("cardDAV"), cardDAVUnconfirmed: row.oldText("cardDAVUnconfirmed"),
            savesContactsToPhone: flag("savesContactsToPhone"), cardDAVOff: flag("cardDAVOff"),
            calDAV: row.oldText("calDAV"), calDAVUnconfirmed: row.oldText("calDAVUnconfirmed"),
            calDAVOff: flag("calDAVOff"), auth: auth == "oauth" ? "oauth" : "password",
            provider: provider.isEmpty ? "standard" : provider,
            calendarVia: text("calendarVia") == "graph" ? "graph" : "calDAV",
            contactsVia: text("contactsVia") == "graph" ? "graph" : "cardDAV")
    }

    /// The accounts whose local new-mail notices were on.
    func notifyingAccounts() throws(HandoverError) -> Set<String> {
        try read { database in
            guard try Self.has("new_mail_notice", database) else { return [] }
            let ids = try Row.fetchAll(database, sql: "SELECT accountId FROM new_mail_notice").compactMap {
                $0.oldText("accountId")
            }
            return Set(ids.map { $0.uppercased() })
        }
    }

    /// Every subscribed calendar, by name.
    func subscriptions() throws(HandoverError) -> [OldSubscription] {
        try read { database in
            guard try Self.has("calendar_subscription", database) else { return [] }
            return try Row.fetchAll(database, sql: """
                SELECT s.key AS subKey, c.name AS name, c.color AS color
                FROM calendar_subscription s JOIN calendar c ON c.id = s.calendarId ORDER BY c.name, c.id
                """
            ).compactMap { row in
                guard let key = row.oldText("subKey").flatMap(UUID.init(uuidString:))?.uuidString else {
                    return nil
                }
                return OldSubscription(key: key, name: row.oldText("name") ?? "", color: row.oldInteger("color") ?? 0)
            }
        }
    }

    /// Each account's phone contacts' records: whether it saved them, its group and the phone
    /// contacts made. Only the accounts carried: a removed account's records went with it.
    func phoneContacts(_ accounts: [OldAccount]) throws(HandoverError) -> [OldPhoneContacts] {
        try read { database in
            let exports = try Self.has("phone_export", database)
            let groups = try Self.has("phone_export_group", database)
            var out: [OldPhoneContacts] = []
            for account in accounts {
                let identifiers = exports
                    ? try Row.fetchAll(
                        database,
                        sql: "SELECT phoneIdentifier FROM phone_export WHERE accountId = ? ORDER BY contactId",
                        arguments: [account.storedID]
                    ).compactMap { $0.oldText("phoneIdentifier") }
                    : []
                let group = groups
                    ? try Row.fetchOne(
                        database, sql: "SELECT groupIdentifier FROM phone_export_group WHERE accountId = ?",
                        arguments: [account.storedID]
                    )?.oldText("groupIdentifier")
                    : nil
                guard account.savesContactsToPhone || group != nil || !identifiers.isEmpty else { continue }
                out.append(OldPhoneContacts(
                    address: account.email.lowercased(), saves: account.savesContactsToPhone, group: group,
                    identifiers: identifiers))
            }
            return out
        }
    }

    /// The owner's favourite folders of the accounts carried, by the account's id (lower case, as
    /// the engine has it) and the folder's path on the server.
    func favorites(_ accounts: [OldAccount]) throws(HandoverError) -> [OldFavorite] {
        try read { database in
            guard try Self.has("folder", database) else { return [] }
            let carried = Dictionary(
                accounts.map { ($0.storedID, $0.id.lowercased()) }, uniquingKeysWith: { first, _ in first })
            return try Row.fetchAll(database, sql: "SELECT * FROM folder ORDER BY accountId, path").compactMap { row in
                guard row.oldFlag("isFavorite") == true, let stored = row.oldText("accountId"),
                    let account = carried[stored], let path = row.oldText("path"), !path.isEmpty
                else { return nil }
                return OldFavorite(account: account, path: path)
            }
        }
    }

    /// How the owner chose a sender's mail is sorted (always Focused, always Other), by the
    /// sender's address, lower-cased.
    func senderOverrides() throws(HandoverError) -> [String: OldFocus] {
        try read { database in
            guard try Self.has("sender_override", database) else { return [:] }
            var overrides: [String: OldFocus] = [:]
            for row in try Row.fetchAll(database, sql: "SELECT email, class FROM sender_override") {
                guard let email = row.oldText("email")?.lowercased(), !email.isEmpty,
                    let focus = row.oldText("class").flatMap(OldFocus.init(rawValue:))
                else { continue }
                overrides[email] = focus
            }
            return overrides
        }
    }

    /// The calendars by the store's number: the account's id (lower case; nil for a subscribed
    /// calendar) and the address its server gave it, as the engine finds it again.
    func calendars() throws(HandoverError) -> [Int64: OldCalendarPlace] {
        try read { database in
            guard try Self.has("calendar", database) else { return [:] }
            var places: [Int64: OldCalendarPlace] = [:]
            for row in try Row.fetchAll(database, sql: "SELECT id, accountId, href FROM calendar") {
                let id: (any DatabaseValueConvertible)? = row["id"]
                guard let number = id as? Int64, let href = row.oldText("href"), !href.isEmpty else { continue }
                let account = row.oldText("accountId").flatMap(UUID.init(uuidString:))?.uuidString.lowercased()
                places[number] = OldCalendarPlace(account: account, href: href)
            }
            return places
        }
    }
}
