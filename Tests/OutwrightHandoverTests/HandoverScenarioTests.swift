// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightHandover
@testable import OutwrightUI

/// The setup file an import carried, opened as the engine opens it.
private func carried(_ request: CommandRequest?) throws -> OpenedSetup {
    try OpenedSetup(OldSetup(
        file: Data(base64Encoded: request?.params["data"] ?? "") ?? Data(),
        passphrase: request?.params["passphrase"] ?? "", settings: [:], push: nil, accounts: 1, phoneContacts: []))
}

/// An old phone's handover into the new engine: what it reads, what it brings, and how it goes on
/// when it cannot finish.
@Suite struct HandoverScenarioTests {
    @Test(.scenario) @MainActor func anOldPhoneIsHandedOverAndRetriesWhatFailed() async throws {
        try await step("a phone the Swift engine never ran on has nothing to hand over") {
            let phone = try OldPhone()
            try #expect(phone.handover().readOldSetup() == nil)
            let engine = HandedEngine()
            let app = engine.app(phone)
            await app.startEngine()
            #expect(await engine.sent("setup.import").isEmpty)
            #expect(await engine.sent("push.import_registry").isEmpty)
            let set = await engine.settingsSet()
            #expect(set["focused"] == nil && set["default_account"] == nil)
            #expect(app.handover.screen == nil)
            #expect(!app.handover.pending)
        }

        // One phone with two accounts and what goes with them, read and then handed over.
        let phone = try OldPhone()
        let pat = try phone.account("pat@example.org", signature: "Pat\nexample.org", calDAVOff: true)
        let work = try phone.account(
            "pat@work.example.org", password: nil, auth: "oauth", provider: "microsoft", refreshToken: "refresh-1",
            sortOrder: 1)
        try phone.account("bare@example.org", provider: "", sortOrder: 2)
        try phone.notices(pat)
        try phone.push(pat, email: "pat@example.org")
        phone.issuedAddress(pat)
        try phone.outbox(pat, subject: "Unsent quarterly figures")
        try phone.folder(pat, path: "Projects", favorite: true)
        try phone.folder(pat, path: "Old", favorite: false)
        try phone.senderOverride("Kim@example.org", "other")
        let workCalendar = try phone.calendar(pat, href: "/cal/pat/work/", name: "Work")
        _ = try phone.calendar(pat, href: "/cal/pat/home/", name: "Home")
        let key = UUID()
        try phone.subscription("Holidays", key: key, address: "https://cal.example.org/s3cret/holidays.ics")
        let holidays = try phone.subscribedCalendar(key: key)
        phone.keychain.set(
            Data("-----BEGIN PGP PRIVATE KEY BLOCK-----".utf8), service: OldKeychainServices.engine,
            account: "openpgp.ABCD")
        phone.defaults.set(false, forKey: "focusedInbox")
        phone.defaults.set(pat.uuidString, forKey: "defaultAccount")
        phone.defaults.set([workCalendar, holidays], forKey: SettingsKeys.shownCalendars)
        phone.defaults.set([String(workCalendar): 0xFF0000], forKey: SettingsKeys.calendarColors)

        try await step("the file carries every account with its secrets, servers, calendars and the build's parts") {
            let read = try #require(try phone.handover(parts: [KeysPart()], clientIDs: ["microsoft": "client-1"])
                .readOldSetup())
            #expect(read.accounts == 3)
            let file = try OpenedSetup(read)
            let accounts = file.list("accounts", "accounts")
            let first = try #require(accounts.first)
            let account = try #require(first["account"] as? [String: Any])
            #expect((account["id"] as? [String: Any])?["raw"] as? String == pat.uuidString)
            #expect(account["signature"] as? String == "Pat\nexample.org")
            #expect(account["calDAVOff"] as? Bool == true)
            #expect((account["imap"] as? [String: Any])?["host"] as? String == "imap.example.org")
            #expect(first["password"] as? String == "hunter2")
            #expect(first["notifies"] as? Bool == true)
            let second = accounts[1]
            #expect(((second["account"] as? [String: Any])?["id"] as? [String: Any])?["raw"] as? String == work.uuidString)
            #expect(second["refreshToken"] as? String == "refresh-1")
            #expect(second["clientID"] as? String == "client-1")
            #expect(second["password"] == nil)
            #expect(second["notifies"] as? Bool == false)
            // One kept without a provider is handed over as a standard one (#175), `own-server` as it was.
            let providers = accounts.map { ($0["account"] as? [String: Any])?["provider"] as? String }
            #expect(providers == ["own-server", "microsoft", "standard"])
            let calendars = file.list("subscriptions", "calendars")
            #expect(calendars.first?["address"] as? String == "https://cal.example.org/s3cret/holidays.ics")
            #expect(file.list("openpgp", "ownKeys").first?["address"] as? String == "pat@example.org")
            // The settings the engine acts on, and the push registry as `push.import_registry` takes it.
            #expect(read.settings == ["focused": .bool(false), "default_account": .text(pat.uuidString.lowercased())])
            let push = try #require(read.push)
            let registry = try #require(try JSONSerialization.jsonObject(with: push) as? [String: Any])
            let device = try #require(registry["device"] as? [String: Any])
            #expect(device["id"] as? String == "device-1")
            #expect(device["secret"] as? String == "device-secret")
            #expect(device["token"] as? String == Data([0xAB, 0xCD, 0x01]).base64EncodedString())
            let registration = try #require((registry["registrations"] as? [[String: Any]])?.first)
            #expect(registration["subscription"] as? String == "sub-1")
            #expect(registration["method"] as? String == "jmap")
            #expect(registration["keys"] as? String == OldPhone.keys.base64EncodedString())
            let issued = try #require((registry["issued"] as? [[String: Any]])?.first)
            #expect(issued["address"] as? String == "https://push.example.org/v1/channels/channel-2")
            #expect(registry["dropped"] as? [String] == [pat.uuidString])
        }

        try await step("the engine gets all of it once, the outbox is dropped quietly, and the old items go") {
            let engine = HandedEngine()
            let account = pat.uuidString.lowercased()
            let folder = { (id: String, path: String) -> JSONValue in
                .object(["id": .string(id), "account": .string(account), "name": .string(path), "path": .string(path)])
            }
            engine.answer("mail.folders", with: [ScriptedEngine.result(.object([
                "folders": .array([folder("f1", "Projects"), folder("f2", "Old")])
            ]))])
            engine.calendars([
                "/cal/pat/work/": "k1", "/cal/pat/home/": "k2", "subscription:" + key.uuidString: "k3"
            ])
            let app = engine.app(phone, parts: [KeysPart()])
            await app.startEngine()

            let imports = await engine.sent("setup.import")
            #expect(imports.count == 1)
            #expect(imports.first?.params["handover"] == "yes")
            let file = try carried(imports.first)
            #expect(Set(file.parts.keys) == ["accounts", "subscriptions", "openpgp"])
            let text = String(data: try JSONSerialization.data(withJSONObject: file.parts), encoding: .utf8) ?? ""
            #expect(!text.contains("Unsent quarterly figures"))

            let set = await engine.settingsSet()
            #expect(set["focused"] == .bool(false))
            #expect(set["default_account"] == .string(account))
            let registry = await engine.sent("push.import_registry")
            #expect(registry.count == 1)
            #expect(await engine.sent("mail.favorite").map(\.params) == [["folder": "f1", "on": "yes"]])
            #expect(await engine.sent("mail.focus").map(\.params) == [["sender": "kim@example.org", "to": "other"]])
            let shown = phone.defaults.array(forKey: SettingsKeys.shownCalendars) as? [String]
            #expect(Set(shown ?? []) == ["k1", "k3"])
            #expect(phone.defaults.dictionary(forKey: SettingsKeys.calendarColors) as? [String: Int] == ["k1": 0xFF0000])

            #expect(app.handover.screen == .moved)
            #expect(!app.handover.pending)
            #expect(!FileManager.default.fileExists(atPath: phone.storeURL.path))
            #expect(!FileManager.default.fileExists(atPath: phone.container.appendingPathComponent("push-registry.json").path))
            // The App Attest key the relay knows the device by stays.
            #expect(phone.keychain.keys.map(\.account) == [OldKeychainServices.attestKey])
            app.handover.seen()
            #expect(app.handover.screen == nil)

            // Nothing is set twice when the folders are read again.
            await app.reloadEngineFolders()
            #expect(await engine.sent("mail.favorite").count == 1)
        }

        try await step("the keychain is read under the build's names, and a build that names none leaves it alone") {
            let old = try OldPhone()
            let names = OldKeychainNames(engine: "org.example.old", push: "org.example.old.push")
            let mine = try old.account("pat@example.org", password: nil)
            old.keychain.set(Data("hunter2".utf8), service: "org.example.old", account: mine.uuidString)
            old.keychain.set(Data("device".utf8), service: OldKeychainServices.push, account: "device")
            let read = try #require(try old.handover(names: names).readOldSetup())
            try #expect(OpenedSetup(read).list("accounts", "accounts").first?["password"] as? String == "hunter2")

            let none = old.handover(names: .none)
            let bare = try #require(try none.readOldSetup())
            let accounts = try OpenedSetup(bare).list("accounts", "accounts")
            #expect(accounts.count == 1)
            #expect(accounts.first?["password"] == nil)
            try none.removeOldSetup()
            #expect(old.keychain.keys.count == 2)
        }

        try await step("the calendars shown wait until every shown one is found") {
            let old = try OldPhone()
            let owner = try old.account("pat@example.org")
            let work = try old.calendar(owner, href: "/cal/pat/work/", name: "Work")
            let team = try old.calendar(owner, href: "/cal/pat/team/", name: "Team")
            _ = try old.calendar(owner, href: "/cal/pat/home/", name: "Home")
            old.defaults.set([work, team], forKey: SettingsKeys.shownCalendars)

            let engine = HandedEngine()
            engine.answer("mail.folders", with: [ScriptedEngine.result(.object(["folders": .array([])]))])
            // The account is there and has not synced: Team is on its way.
            engine.answer("accounts.list", with: [ScriptedEngine.result(.object(["accounts": .array([.object([
                "id": .string(owner.uuidString.lowercased()), "name": .string("Pat"),
                "address": .string("pat@example.org"), "provider": .string("standard"),
                "sync": .object(["state": .string("syncing"), "pending": .number(0)])
            ])])]))])
            engine.calendars(["/cal/pat/work/": "k1", "/cal/pat/home/": "k2"])
            let app = engine.app(old)
            await app.startEngine()
            #expect(await !engine.sent("calendar.find").isEmpty)
            #expect(old.defaults.array(forKey: SettingsKeys.shownCalendars) == nil)

            // Once every one is found the view is the old one: Home, made since, is not in it.
            engine.calendars(["/cal/pat/work/": "k1", "/cal/pat/home/": "k2", "/cal/pat/team/": "k4"])
            await app.handover.applyCarry()
            let shown = old.defaults.array(forKey: SettingsKeys.shownCalendars) as? [String]
            #expect(Set(shown ?? []) == ["k1", "k4"])
        }

        try await step("a handover cut short resumes by the same ids and sets the settings once") {
            let old = try OldPhone()
            let owner = try old.account("pat@example.org")
            try old.push(owner, email: "pat@example.org")
            old.defaults.set(false, forKey: "focusedInbox")
            let engine = HandedEngine()
            engine.fail("push.import_registry")
            let first = engine.app(old)
            await first.startEngine()
            #expect(first.handover.pending)
            #expect(FileManager.default.fileExists(atPath: old.storeURL.path))
            #expect(old.keychain.keys.contains { $0.account == owner.uuidString })

            engine.fail(nil)
            let again = engine.app(old)
            await again.startEngine()
            #expect(!again.handover.pending)
            #expect(!FileManager.default.fileExists(atPath: old.storeURL.path))
            let imports = await engine.sent("setup.import")
            #expect(imports.count == 2)
            let ids = try imports.map { request in
                try carried(request).list("accounts", "accounts").compactMap {
                    (($0["account"] as? [String: Any])?["id"] as? [String: Any])?["raw"] as? String
                }
            }
            #expect(ids == [[owner.uuidString], [owner.uuidString]])
            #expect(await engine.sent("push.import_registry").count == 2)
            let focused = await engine.settingsRequests().filter {
                $0["operation"]?.string == "settings.set" && $0["key"]?.string == "focused"
            }
            #expect(focused.count == 1)
        }

        try await step("before the first unlock nothing is handed over, and the unlock goes on with it") {
            let old = try OldPhone()
            _ = try old.account("pat@example.org")
            old.keychain.isLocked = true
            let engine = HandedEngine()
            let app = engine.app(old)
            await app.startEngine()
            #expect(await engine.sent("setup.import").isEmpty)
            #expect(app.handover.pending)
            #expect(app.handover.screen == nil)
            #expect(FileManager.default.fileExists(atPath: old.storeURL.path))

            old.keychain.isLocked = false
            await app.handover.protectedDataBecameAvailable()
            let imports = await engine.sent("setup.import")
            #expect(imports.count == 1)
            try #expect(carried(imports.first).list("accounts", "accounts").first?["password"] as? String == "hunter2")
            #expect(!app.handover.pending)
        }

        try await step("Add account does not open as a first run before the handover has run") {
            let old = try OldPhone()
            _ = try old.account("pat@example.org")
            let engine = HandedEngine()
            let zone = engine.hold("sync.zone_changed")
            let app = engine.app(old)
            app.appeared()
            let start = Task { await app.startEngine() }
            try await zone.reached()
            // Something reads the accounts while the start has not reached the handover yet.
            await app.reloadEngineAccounts()
            #expect(!app.isAddingAccount)
            zone.release()
            _ = try await finished(start, "the start")
            #expect(await engine.sent("setup.import").count == 1)
            #expect(!app.isAddingAccount)
        }

        try await step("a reading waits for the handover under way, and the first run closes when it brings accounts") {
            let old = try OldPhone()
            _ = try old.account("pat@example.org")
            let engine = HandedEngine()
            let handing = engine.hold("setup.import")
            let app = engine.app(old)
            app.isAddingAccount = true
            #expect(app.addingFirstAccount)
            let start = Task { await app.startEngine() }
            try await handing.reached()
            await app.engineAnswered()
            #expect(!app.engineAccountsRead)
            #expect(!app.hasNoAccount)
            handing.release()
            _ = try await finished(start, "the start")
            #expect(app.engineAccountsRead)
            #expect(!app.handover.pending)
            #expect(!app.isAddingAccount)
        }

        try await step("a report with skips keeps everything and tries again, also when the app starts suspended") {
            let old = try OldPhone()
            let owner = try old.account("pat@example.org")
            let engine = HandedEngine()
            engine.report(skipping: [("account", "pat@example.org", "failed")])
            let first = engine.app(old)
            await first.startEngine()
            #expect(first.handover.pending)
            #expect(FileManager.default.fileExists(atPath: old.storeURL.path))
            #expect(old.keychain.keys.contains { $0.account == owner.uuidString })

            engine.answer("setup.import", with: nil)
            let again = engine.app(old)
            again.engineSuspended = true
            await again.startEngine()
            #expect(await engine.sent("setup.import").count == 1)
            let listedBefore = await engine.sent("accounts.list").count
            await again.engineToFront()
            #expect(await engine.sent("setup.import").count == 2)
            #expect(!again.handover.pending)
            #expect(!FileManager.default.fileExists(atPath: old.storeURL.path))
            #expect(await engine.sent("accounts.list").count > listedBefore)
        }

        try await step("a part not in this build is kept for a build that has it, and the app goes on") {
            let old = try OldPhone()
            let owner = try old.account("pat@example.org")
            let engine = HandedEngine()
            engine.report(skipping: [("part", "S/MIME certificates", "notInThisBuild")])
            let app = engine.app(old)
            await app.startEngine()
            #expect(app.handover.screen == .notMoved)
            #expect(!app.handover.pending)
            #expect(FileManager.default.fileExists(atPath: old.storeURL.path))
            #expect(old.keychain.keys.contains { $0.account == owner.uuidString })
        }

        try await step("a handover that fails three times goes on, a later one that goes through removes the store") {
            let old = try OldPhone()
            _ = try old.account("pat@example.org")
            let engine = HandedEngine()
            engine.fail("setup.import")
            for attempt in 1...3 {
                let app = engine.app(old)
                await app.startEngine()
                #expect(app.handover.pending == (attempt < 3), "attempt \(attempt)")
                #expect((app.handover.screen == .notMoved) == (attempt == 3), "attempt \(attempt)")
            }
            #expect(FileManager.default.fileExists(atPath: old.storeURL.path))
            engine.fail(nil)
            await engine.app(old).startEngine()
            #expect(!FileManager.default.fileExists(atPath: old.storeURL.path))
        }

        try await step("a cancelled import is no failure and runs again on the next resume") {
            let old = try OldPhone()
            _ = try old.account("pat@example.org")
            let engine = HandedEngine()
            engine.fail("setup.import", code: "cancelled")
            let app = engine.app(old)
            await app.startEngine()
            #expect(app.handover.pending)
            #expect(app.handover.screen != .notMoved)

            engine.fail(nil)
            await app.engineToBackground(grace: .seconds(1))
            await app.engineToFront()
            #expect(await engine.sent("setup.import").count == 2)
            #expect(!app.handover.pending)
            #expect(!FileManager.default.fileExists(atPath: old.storeURL.path))
        }

        try await step("an old setup that is never read says so after the last try") {
            let old = try OldPhone()
            try Data("not a store".utf8).write(to: old.storeURL)
            let engine = HandedEngine()
            for attempt in 1...3 {
                let app = engine.app(old)
                await app.startEngine()
                #expect((app.handover.screen == .notMoved) == (attempt == 3), "attempt \(attempt)")
            }
            #expect(await engine.sent("setup.import").isEmpty)
            #expect(FileManager.default.fileExists(atPath: old.storeURL.path))
        }

        try await step("a part not handed keeps its items, and a left journal goes with its store") {
            let old = try OldPhone()
            _ = try old.account("pat@example.org")
            for name in ["openpgp.ABCD", "smime.EF01"] {
                old.keychain.set(Data("secret".utf8), service: OldKeychainServices.engine, account: name)
            }
            let smime = old.applicationSupport.appendingPathComponent("smime.sqlite")
            try Data("db".utf8).write(to: smime)
            let journals = [
                URL(fileURLWithPath: old.storeURL.path + "-journal"),
                old.applicationSupport.appendingPathComponent("openpgp.sqlite-journal")
            ]
            for journal in journals { try Data("journal".utf8).write(to: journal) }
            let engine = HandedEngine()
            let app = engine.app(old, parts: [KeysPart()])
            await app.startEngine()
            #expect(!app.handover.pending)
            #expect(old.keychain.keys.map(\.account) == ["smime.EF01"])
            #expect(FileManager.default.fileExists(atPath: smime.path))
            #expect(journals.filter { FileManager.default.fileExists(atPath: $0.path) }.isEmpty)
        }
    }
}
