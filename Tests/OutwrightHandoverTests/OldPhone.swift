// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import GRDB
import OutwrightHandoverFakes
@testable import OutwrightHandover

/// A phone as the Swift engine left it, written by the frozen code of the version the handover
/// reads: the tables of its store at its last schema (as `MailStore` made them, copied here as SQL),
/// rows as `MailStore` wrote them, its keychain items under its services and names, and its push
/// registry as `PushRegistry` wrote it. Synthetic `example.org` data only.
final class OldPhone {
    let root: URL
    let applicationSupport: URL
    let container: URL
    let keychain = MemoryKeychain()
    let defaults: UserDefaults
    private var store: DatabaseQueue?

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("old-phone-\(UUID().uuidString)")
        applicationSupport = root.appendingPathComponent("Application Support")
        container = root.appendingPathComponent("group")
        for folder in [applicationSupport, container] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defaults = UserDefaults(suiteName: "old-phone-\(UUID().uuidString)") ?? .standard
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    var storeURL: URL { container.appendingPathComponent("mail.sqlite") }

    /// The services the Swift engine kept its items under, as this phone's build names them.
    static let names = OldKeychainNames(engine: OldKeychainServices.engine, push: OldKeychainServices.push)

    func handover(
        parts: [any OldSetupPart] = [], clientIDs: [String: String] = [:], names: OldKeychainNames = OldPhone.names
    ) -> Handover {
        Handover(
            places: HandoverPlaces(applicationSupport: applicationSupport, container: container), keychain: keychain,
            names: names, defaults: defaults, parts: parts, oauthClientIDs: clientIDs, device: "Test phone")
    }

    /// The store, made with the schema the Swift engine's last version had.
    func database() throws -> DatabaseQueue {
        if let store { return store }
        let made = try DatabaseQueue(path: storeURL.path)
        try made.write { db in try db.execute(sql: Self.schema) }
        store = made
        return made
    }

    // MARK: - What the Swift engine wrote

    @discardableResult
    func account(
        _ email: String, id: UUID = UUID(), name: String = "Pat", password: String? = "hunter2",
        auth: String = "password", provider: String = "own-server", refreshToken: String? = nil,
        signature: String = "Sent from Outwright for iOS", sortOrder: Int = 0, calDAVOff: Bool = false,
        cardDAVOff: Bool = false, savesContactsToPhone: Bool = false
    ) throws -> UUID {
        try database().write { db in
            try db.execute(
                sql: """
                    INSERT INTO account (id, displayName, email, colorIndex, imapHost, imapPort, imapSecurity,
                        smtpHost, smtpPort, smtpSecurity, user, signature, sortOrder, cardDAV, cardDAVUnconfirmed,
                        savesContactsToPhone, cardDAVOff, calDAV, calDAVUnconfirmed, calDAVOff, auth, provider,
                        calendarVia, contactsVia)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    id.uuidString, name, email, 2, "imap.example.org", 993, "tls", "smtp.example.org", 465, "tls",
                    email, signature, sortOrder, "https://dav.example.org/card/", nil, savesContactsToPhone,
                    cardDAVOff, "https://dav.example.org/cal/", nil, calDAVOff, auth, provider,
                    provider == "microsoft" ? "graph" : "calDAV", provider == "microsoft" ? "graph" : "cardDAV"
                ])
        }
        if let password { keychain.set(Data(password.utf8), service: OldKeychainServices.engine, account: id.uuidString) }
        if let refreshToken {
            keychain.set(
                Data(refreshToken.utf8), service: OldKeychainServices.engine, account: id.uuidString + ".microsoft-refresh")
        }
        return id
    }

    /// Local new-mail notices on for the account (`new_mail_notice`).
    func notices(_ account: UUID) throws {
        try database().write { db in
            try db.execute(
                sql: "INSERT INTO new_mail_notice (accountId, uidValidity, lastUID, markedAt) VALUES (?, 1, 0, 0)",
                arguments: [account.uuidString])
        }
    }

    /// A subscribed calendar, its address in the keychain.
    func subscription(_ name: String, key: UUID = UUID(), color: Int = 0x2E9E6B, address: String) throws {
        try database().write { db in
            try db.execute(
                sql: "INSERT INTO calendar (accountId, href, name, color, isReadOnly) VALUES (NULL, ?, ?, ?, 1)",
                arguments: ["subscription:" + key.uuidString, name, color])
            try db.execute(
                sql: "INSERT INTO calendar_subscription (calendarId, key, host) VALUES (?, ?, ?)",
                arguments: [db.lastInsertedRowID, key.uuidString, "cal.example.org"])
        }
        keychain.set(Data(address.utf8), service: OldKeychainServices.engine, account: "subscription." + key.uuidString)
    }

    /// A folder of the account, a favourite of the owner's or not.
    func folder(_ account: UUID, path: String, favorite: Bool) throws {
        try database().write { db in
            try db.execute(
                sql: """
                    INSERT INTO folder (accountId, path, name, kind, uidValidity, isFavorite)
                    VALUES (?, ?, ?, 'other', 1, ?)
                    """, arguments: [account.uuidString, path, path, favorite])
        }
    }

    /// A sender's mail always sorted into Focused or Other (`sender_override`).
    func senderOverride(_ email: String, _ inboxClass: String) throws {
        try database().write { db in
            try db.execute(sql: "INSERT INTO sender_override (email, class) VALUES (?, ?)", arguments: [email, inboxClass])
        }
    }

    /// One of the account's calendars on its server; its number in the store.
    func calendar(_ account: UUID, href: String, name: String) throws -> Int64 {
        try database().write { db in
            try db.execute(
                sql: "INSERT INTO calendar (accountId, href, name, color, isReadOnly) VALUES (?, ?, ?, 3050327, 0)",
                arguments: [account.uuidString, href, name])
            return db.lastInsertedRowID
        }
    }

    /// The number of the subscribed calendar with this key.
    func subscribedCalendar(key: UUID) throws -> Int64 {
        try database().read { db in
            try Int64.fetchOne(db, sql: "SELECT calendarId FROM calendar_subscription WHERE key = ?", arguments: [key.uuidString]) ?? 0
        }
    }

    /// A message written and waiting in the outbox to be sent: its row in Drafts and its queued send.
    func outbox(_ account: UUID, subject: String) throws {
        try database().write { db in
            try db.execute(
                sql: """
                    INSERT INTO folder (accountId, path, name, kind, uidValidity, isFavorite)
                    VALUES (?, 'Drafts', 'Drafts', 'drafts', 1, 0)
                    """, arguments: [account.uuidString])
            let folder = db.lastInsertedRowID
            try db.execute(
                sql: """
                    INSERT INTO message (accountId, folderId, uid, threadId, fromName, fromEmail, toJSON, ccJSON,
                        subject, preview, date, isRead, isFlagged, hasAttachment, isInvitation, inboxClass, body)
                    VALUES (?, ?, 0, 't1', 'Pat', 'pat@example.org', '[{"email":"kim@example.org"}]', '[]', ?, 'Hello',
                        0, 1, 0, 0, 0, 'focused', ?)
                    """, arguments: [account.uuidString, folder, subject, Data("Subject: \(subject)\r\n\r\nHello".utf8)])
            let message = db.lastInsertedRowID
            try db.execute(
                sql: "INSERT INTO pending_action (accountId, action, sourceFolderId, sourceUid) VALUES (?, ?, ?, 0)",
                arguments: [account.uuidString, Data(#"{"send":{"draftID":{"raw":\#(message)}}}"#.utf8), folder])
        }
    }

    /// The phone contacts the Swift engine made for the account, and its group.
    func phoneExport(_ account: UUID, group: String?, identifiers: [String]) throws {
        try database().write { db in
            for (contact, identifier) in identifiers.enumerated() {
                try db.execute(
                    sql: "INSERT INTO phone_export (accountId, contactId, phoneIdentifier) VALUES (?, ?, ?)",
                    arguments: [account.uuidString, contact + 1, identifier])
            }
            if let group {
                try db.execute(
                    sql: "INSERT INTO phone_export_group (accountId, groupIdentifier) VALUES (?, ?)",
                    arguments: [account.uuidString, group])
            }
        }
    }

    /// The Web Push keys of a subscription, as the relay's layout keeps them (48 bytes).
    static let keys = Data((0..<48).map { UInt8($0) })

    /// Push on for the account through JMAP, as `PushRegistry` wrote it, with the relay device.
    func push(_ account: UUID, email: String, subscription: String = "sub-1") throws {
        let registry: [String: Any] = [
            subscription: [
                "account": [
                    "id": ["raw": account.uuidString], "displayName": "Pat", "email": email, "colorIndex": 2,
                    "imap": ["host": "imap.example.org", "port": 993, "security": "tls"],
                    "smtp": ["host": "smtp.example.org", "port": 465, "security": "tls"], "user": email,
                    "signature": "", "sortOrder": 0, "savesContactsToPhone": false, "cardDAVOff": false,
                    "calDAVOff": false, "auth": "password", "provider": "own-server", "calendarVia": "calDAV",
                    "contactsVia": "cardDAV"
                ],
                "relay": ["id": subscription, "pushURL": "https://push.example.org/v1/push/\(subscription)"],
                "method": "jmap", "handle": "jmap-\(subscription)"
            ]
        ]
        try JSONSerialization.data(withJSONObject: registry, options: [.sortedKeys])
            .write(to: container.appendingPathComponent("push-registry.json"))
        keychain.set(Self.keys, service: OldKeychainServices.push, account: "keys." + subscription)
        let device = #"{"device":{"deviceID":"device-1","secret":"device-secret"},"token":"q80B"}"#
        keychain.set(Data(device.utf8), service: OldKeychainServices.push, account: "device")
        keychain.set(Data("attest-key".utf8), service: OldKeychainServices.push, account: OldKeychainServices.attestKey)
        try Data("{}".utf8).write(to: container.appendingPathComponent("push-watermarks.json"))
    }

    /// An address issued for the account and not checked yet, and its dropped flag, in the vault.
    func issuedAddress(_ account: UUID) {
        let issued = #"""
            {"account":{"id":{"raw":"\#(account.uuidString)"}},"relay":{"id":"sub-2","pushURL":"https://push.example.org/v1/push/sub-2"},"method":"worker","address":{"handle":"channel-2","url":"https://push.example.org/v1/channels/channel-2"}}
            """#
        keychain.set(Data(issued.utf8), service: OldKeychainServices.push, account: "issued." + account.uuidString)
        keychain.set(Data([1]), service: OldKeychainServices.push, account: "dropped." + account.uuidString)
    }

    /// The tables the handover reads, and those it drops, at the Swift engine's last schema.
    static let schema = """
        CREATE TABLE account (
            id TEXT PRIMARY KEY, displayName TEXT NOT NULL, email TEXT NOT NULL,
            colorIndex INTEGER NOT NULL, imapHost TEXT NOT NULL, imapPort INTEGER NOT NULL,
            imapSecurity TEXT NOT NULL, smtpHost TEXT NOT NULL, smtpPort INTEGER NOT NULL,
            smtpSecurity TEXT NOT NULL, user TEXT NOT NULL, signature TEXT NOT NULL,
            sortOrder INTEGER NOT NULL, cardDAV TEXT, cardDAVUnconfirmed TEXT, savesContactsToPhone INTEGER NOT NULL DEFAULT 0, cardDAVOff INTEGER NOT NULL DEFAULT 0, calDAV TEXT, calDAVUnconfirmed TEXT, calDAVOff INTEGER NOT NULL DEFAULT 0, auth TEXT NOT NULL DEFAULT 'password', provider TEXT NOT NULL DEFAULT 'own-server', calendarVia TEXT NOT NULL DEFAULT 'calDAV', contactsVia TEXT NOT NULL DEFAULT 'cardDAV', folderPrefix TEXT, folderRefusal TEXT, folderRefusalGaveUp INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE folder (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            accountId TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
            path TEXT NOT NULL, name TEXT NOT NULL, kind TEXT NOT NULL,
            uidValidity INTEGER NOT NULL, isFavorite INTEGER NOT NULL, heldSince REAL, delimiter TEXT, highestModSeq INTEGER,
            UNIQUE (accountId, path));
        CREATE TABLE message (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            accountId TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
            folderId INTEGER NOT NULL REFERENCES folder(id) ON DELETE CASCADE,
            uid INTEGER NOT NULL, threadId TEXT NOT NULL,
            fromName TEXT, fromEmail TEXT NOT NULL, toJSON TEXT NOT NULL, ccJSON TEXT NOT NULL,
            subject TEXT NOT NULL, preview TEXT NOT NULL, date REAL NOT NULL,
            isRead INTEGER NOT NULL, isFlagged INTEGER NOT NULL,
            hasAttachment INTEGER NOT NULL, isInvitation INTEGER NOT NULL,
            inboxClass TEXT NOT NULL, messageIdHeader TEXT, body BLOB, notSent TEXT, protection BLOB, submittedTo BLOB, isProtected INTEGER NOT NULL DEFAULT 0, isDecrypted INTEGER NOT NULL DEFAULT 0, serverKnown INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE pending_action (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            accountId TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
            action BLOB NOT NULL, sourceFolderId INTEGER, sourceUid INTEGER NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, triedAt REAL);
        CREATE TABLE phone_export (
            accountId TEXT NOT NULL, contactId INTEGER NOT NULL, phoneIdentifier TEXT NOT NULL,
            PRIMARY KEY (accountId, contactId));
        CREATE TABLE phone_export_group (accountId TEXT PRIMARY KEY, groupIdentifier TEXT NOT NULL);
        CREATE TABLE "calendar" (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            accountId TEXT REFERENCES account(id) ON DELETE CASCADE,
            href TEXT NOT NULL, name TEXT NOT NULL, color INTEGER NOT NULL,
            isReadOnly INTEGER NOT NULL, isDefault INTEGER NOT NULL DEFAULT 0,
            syncToken TEXT, windowListedFrom INTEGER, gone INTEGER NOT NULL DEFAULT 0,
            UNIQUE (accountId, href));
        CREATE TABLE calendar_subscription (
            calendarId INTEGER PRIMARY KEY REFERENCES calendar(id) ON DELETE CASCADE,
            key TEXT NOT NULL UNIQUE, host TEXT NOT NULL,
            etag TEXT, lastModified TEXT, bodyHash TEXT, fetchedAt REAL, failure TEXT);
        CREATE TABLE sender_override (email TEXT PRIMARY KEY, class TEXT NOT NULL);
        CREATE TABLE new_mail_notice (
            accountId TEXT PRIMARY KEY REFERENCES account(id) ON DELETE CASCADE,
            uidValidity INTEGER NOT NULL, lastUID INTEGER NOT NULL, markedAt REAL NOT NULL);
        """
}

/// What a setup file holds, opened as the engine opens it.
struct OpenedSetup {
    let parts: [String: Any]

    init(_ setup: OldSetup) throws {
        let bundle = try SetupBundle.opened(setup.file, passphrase: Passphrase(typed: setup.passphrase))
        var parts: [String: Any] = [:]
        for (name, part) in bundle.parts {
            parts[name] = try JSONSerialization.jsonObject(with: part.content)
        }
        self.parts = parts
    }

    /// The part's list under `key`.
    func list(_ part: String, _ key: String) -> [[String: Any]] {
        ((parts[part] as? [String: Any])?[key] as? [[String: Any]]) ?? []
    }
}
