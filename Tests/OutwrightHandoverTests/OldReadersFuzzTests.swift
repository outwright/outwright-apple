// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import GRDB
import OutwrightHandoverFakes
import Testing

@testable import OutwrightHandover

/// What the Swift engine left is read as hostile: a store whose rows hold values of any type (SQLite
/// keeps whatever a column is given), a store cut short or damaged, a push registry of any bytes.
/// Each reads what it can or fails as unreadable, and never traps: a trap at the handover would end
/// the app at every start.
@Suite struct OldReadersFuzzTests {
    /// Values of every type SQLite keeps, the wrong ones for each column among them, and a UUID so
    /// some rows are read whole.
    static let values: [String] = [
        "NULL", "0", "1", "-1", "9223372036854775807", "1.5", "'text'", "X'00FF'", "''",
        "'6F1C2E4A-8B3D-4C5E-9F20-1A2B3C4D5E6F'", "'focused'", "'subscription:x'"
    ]

    static let tables: [String: [String]] = [
        "account": [
            "id", "displayName", "email", "colorIndex", "imapHost", "imapPort", "imapSecurity", "smtpHost", "smtpPort",
            "smtpSecurity", "user", "signature", "sortOrder", "cardDAV", "savesContactsToPhone", "cardDAVOff", "calDAV",
            "calDAVOff", "auth", "provider", "calendarVia", "contactsVia"
        ],
        "folder": ["accountId", "path", "isFavorite"],
        "new_mail_notice": ["accountId"],
        "calendar": ["id", "accountId", "href", "name", "color"],
        "calendar_subscription": ["calendarId", "key"],
        "sender_override": ["email", "class"],
        "phone_export": ["accountId", "contactId", "phoneIdentifier"],
        "phone_export_group": ["accountId", "groupIdentifier"]
    ]

    @Test func aStoreOfAnyValuesReadsWithoutTrapping() throws {
        var random = SplitMix64(seed: 0x0_1d57_04e)
        for _ in 0..<40 {
            let phone = try OldPhone()
            let queue = try DatabaseQueue(path: phone.storeURL.path)
            try queue.write { db in
                for (table, columns) in Self.tables.sorted(by: { $0.key < $1.key }) {
                    try db.execute(sql: "CREATE TABLE \"\(table)\" (\(columns.joined(separator: ",")))")
                    for _ in 0..<8 {
                        let row = columns.map { _ in Self.values[Int(random.next() % UInt64(Self.values.count))] }
                        try db.execute(
                            sql: "INSERT INTO \"\(table)\" (\(columns.joined(separator: ","))) VALUES (\(row.joined(separator: ",")))")
                    }
                }
            }
            phone.defaults.set([Int64(random.next() % 9), 1], forKey: "shownCalendars")
            phone.defaults.set(["1": 0xFF0000, "x": "y"], forKey: "calendarColors")
            phone.keychain.set(Data([0xFF, 0xFE]), service: OldKeychainServices.engine, account: "6F1C2E4A-8B3D-4C5E-9F20-1A2B3C4D5E6F")
            _ = try? phone.handover().readOldSetup()
        }
    }

    @Test func aStoreCutShortOrDamagedReadsWithoutTrapping() throws {
        var random = SplitMix64(seed: 0xc07_5407)
        let source = try OldPhone()
        let pat = try source.account("pat@example.org")
        try source.folder(pat, path: "Projects", favorite: true)
        try source.senderOverride("kim@example.org", "other")
        try source.subscription("Holidays", address: "https://cal.example.org/s3cret/holidays.ics")
        _ = try source.database().writeWithoutTransaction { try $0.checkpoint(.truncate) }
        let whole = try Data(contentsOf: source.storeURL)
        for _ in 0..<60 {
            let phone = try OldPhone()
            var bytes = whole.prefix(Int(random.next() % UInt64(whole.count + 1)))
            for _ in 0..<Int(random.next() % 8) where !bytes.isEmpty {
                let at = bytes.startIndex + Int(random.next() % UInt64(bytes.count))
                bytes[at] ^= UInt8(truncatingIfNeeded: random.next() | 1)
            }
            try Data(bytes).write(to: phone.storeURL)
            do throws(HandoverError) {
                _ = try phone.handover().readOldSetup()
            } catch {
                #expect(error == .unreadable)
            }
        }
    }

    @Test func aPushRegistryOfAnyBytesReadsWithoutTrapping() throws {
        var random = SplitMix64(seed: 0x9_0541)
        let account = "6F1C2E4A-8B3D-4C5E-9F20-1A2B3C4D5E6F"
        let shapes: [String] = [
            #"{"s":{"account":{"id":{"raw":"\#(account)"}},"relay":{"id":"s","pushURL":"https://p.example.org/x"},"handle":"h"}}"#,
            #"{"s":{"account":{"id":{"raw":1}},"relay":{"id":2,"pushURL":[]}}}"#,
            #"{"device":{"deviceID":"d","secret":"s"},"token":"!!"}"#,
            #"{"relay":{"id":"s","pushURL":"https://p.example.org/x"},"method":"worker","address":{"handle":"h","url":"x"}}"#
        ]
        for round in 0..<200 {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("registry-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("push-registry.json")
            let keychain = MemoryKeychain()
            func arbitrary() -> Data {
                if round.isMultiple(of: 2) {
                    var shape = Data(shapes[Int(random.next() % UInt64(shapes.count))].utf8)
                    if !shape.isEmpty, random.next() % 2 == 0 {
                        shape[Int(random.next() % UInt64(shape.count))] = UInt8(truncatingIfNeeded: random.next())
                    }
                    return shape
                }
                return Data((0..<Int(random.next() % 512)).map { _ in UInt8(truncatingIfNeeded: random.next()) })
            }
            try arbitrary().write(to: file)
            for name in ["device", "keys.s", "issued." + account, "dropped." + account] {
                keychain.set(arbitrary(), service: OldKeychainServices.push, account: name)
            }
            let registry = OldPushRegistry(file: file, keychain: keychain)
            _ = registry.registrations()
            _ = try registry.accountsWithPush()
            if let handed = try registry.handed(accounts: [account]) {
                #expect(try JSONSerialization.jsonObject(with: handed) is [String: Any])
            }
        }
    }
}
