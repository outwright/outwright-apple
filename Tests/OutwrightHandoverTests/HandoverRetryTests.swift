// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightHandover
@testable import OutwrightUI

/// A handover that did not bring everything keeps everything and tries again; one that cannot
/// ever succeed says so and lets the app go on; what it carries beyond the setup file (favourite
/// folders, senders' sorting, the calendars shown and their colours) reaches the engine.
@Suite struct HandoverRetryTests {
    /// A report that skipped something (an account that failed) is a failed handover: the old store
    /// and the keychain items stay, and the next start brings it again and removes them.
    @Test @MainActor func testAReportWithSkipsKeepsEverythingAndTriesAgain() async throws {
        let phone = try OldPhone()
        let pat = try phone.account("pat@example.org")
        let engine = HandedEngine()
        engine.report(skipping: [("account", "pat@example.org", "failed")])
        let first = engine.app(phone)
        await first.startEngine()
        #expect(first.handover.pending)
        #expect(FileManager.default.fileExists(atPath: phone.storeURL.path))
        #expect(phone.keychain.keys.contains { $0.account == pat.uuidString })

        engine.answer("setup.import", with: nil)
        let again = engine.app(phone)
        await again.startEngine()
        #expect(!again.handover.pending)
        #expect(!FileManager.default.fileExists(atPath: phone.storeURL.path))
        #expect(await engine.sent("setup.import").count == 2)
    }

    /// A part this build cannot read will never come: the handover keeps the old store and its
    /// items for a build that can, says so on its screen, and lets the app go on (Add account is
    /// offered again).
    @Test @MainActor func testAPartNotInThisBuildKeepsItAndGoesOn() async throws {
        let phone = try OldPhone()
        let pat = try phone.account("pat@example.org")
        let engine = HandedEngine()
        engine.report(skipping: [("part", "S/MIME certificates", "notInThisBuild")])
        let app = engine.app(phone)
        await app.startEngine()
        #expect(app.handover.screen == .notMoved)
        #expect(!app.handover.pending)
        #expect(FileManager.default.fileExists(atPath: phone.storeURL.path))
        #expect(phone.keychain.keys.contains { $0.account == pat.uuidString })
    }

    /// A handover that keeps failing tries three times, then says so and lets the app go on with
    /// what the engine has, the old store kept; a later start that goes through still removes it.
    @Test @MainActor func testAHandoverFailingThreeTimesGoesOn() async throws {
        let phone = try OldPhone()
        _ = try phone.account("pat@example.org")
        let engine = HandedEngine()
        engine.fail("setup.import")
        for attempt in 1...3 {
            let app = engine.app(phone)
            await app.startEngine()
            #expect(app.handover.pending == (attempt < 3), "attempt \(attempt)")
            #expect((app.handover.screen == .notMoved) == (attempt == 3), "attempt \(attempt)")
        }
        #expect(FileManager.default.fileExists(atPath: phone.storeURL.path))
        engine.fail(nil)
        let later = engine.app(phone)
        await later.startEngine()
        #expect(!FileManager.default.fileExists(atPath: phone.storeURL.path))
    }

    /// An old store that cannot be read at any try: after the last the screen says it was not
    /// moved, rather than the app opening on Add account as on a new phone.
    @Test @MainActor func testAnOldSetupNeverReadSaysSo() async throws {
        let phone = try OldPhone()
        try Data("not a store".utf8).write(to: phone.storeURL)
        let engine = HandedEngine()
        for attempt in 1...3 {
            let app = engine.app(phone)
            await app.startEngine()
            #expect((app.handover.screen == .notMoved) == (attempt == 3), "attempt \(attempt)")
        }
        #expect(await engine.sent("setup.import").isEmpty)
        #expect(FileManager.default.fileExists(atPath: phone.storeURL.path))
    }

    /// A closed part the build does not hand over (S/MIME off) keeps its keychain items and files;
    /// one it hands over has them removed with the store.
    @Test @MainActor func testAPartNotHandedKeepsItsItems() async throws {
        let phone = try OldPhone()
        _ = try phone.account("pat@example.org")
        for name in ["openpgp.ABCD", "smime.EF01"] {
            phone.keychain.set(Data("secret".utf8), service: OldKeychainServices.engine, account: name)
        }
        let smime = phone.applicationSupport.appendingPathComponent("smime.sqlite")
        try Data("db".utf8).write(to: smime)
        let engine = HandedEngine()
        let app = engine.app(phone, parts: [KeysPart()])
        await app.startEngine()
        #expect(!app.handover.pending)
        #expect(phone.keychain.keys.map(\.account) == ["smime.EF01"])
        #expect(FileManager.default.fileExists(atPath: smime.path))
    }

    /// A rollback journal the old app left beside its store or a part's store (killed while
    /// writing) goes with them.
    @Test func testALeftJournalIsRemovedWithItsStore() throws {
        let phone = try OldPhone()
        _ = try phone.account("pat@example.org")
        let journals = [
            URL(fileURLWithPath: phone.storeURL.path + "-journal"),
            phone.applicationSupport.appendingPathComponent("openpgp.sqlite-journal")
        ]
        for journal in journals { try Data("journal".utf8).write(to: journal) }
        try phone.handover(parts: [KeysPart()]).removeOldSetup()
        #expect(journals.filter { FileManager.default.fileExists(atPath: $0.path) }.isEmpty)
    }

    /// The app started in the background, its engine suspended: the handover waits, then runs at
    /// the return to the front, and the accounts it brought are read.
    @Test @MainActor func testAHandoverSuspendedAtStartRunsOnResume() async throws {
        let phone = try OldPhone()
        _ = try phone.account("pat@example.org")
        let engine = HandedEngine()
        let app = engine.app(phone)
        app.engineSuspended = true
        await app.startEngine()
        #expect(await engine.sent("setup.import").isEmpty)
        let listedBefore = await engine.sent("accounts.list").count

        await app.engineToFront()
        #expect(await engine.sent("setup.import").count == 1)
        #expect(!app.handover.pending)
        #expect(!FileManager.default.fileExists(atPath: phone.storeURL.path))
        #expect(await engine.sent("accounts.list").count > listedBefore)
    }

    /// An import cut off (its job cancelled as the app was suspended) is not a failure: it runs
    /// again after the next resume, until it went through.
    @Test @MainActor func testACancelledImportRunsAgainOnResume() async throws {
        let phone = try OldPhone()
        _ = try phone.account("pat@example.org")
        let engine = HandedEngine()
        engine.fail("setup.import", code: "cancelled")
        let app = engine.app(phone)
        await app.startEngine()
        #expect(app.handover.pending)
        #expect(app.handover.screen != .notMoved)

        engine.fail(nil)
        await app.engineToBackground(grace: .seconds(1))
        await app.engineToFront()
        #expect(await engine.sent("setup.import").count == 2)
        #expect(!app.handover.pending)
        #expect(!FileManager.default.fileExists(atPath: phone.storeURL.path))
    }

    /// A handover tried again does not set again what went through the first time: the settings
    /// are set once, so a change the owner made meanwhile stays.
    @Test @MainActor func testARetrySetsTheSettingsOnce() async throws {
        let phone = try OldPhone()
        let pat = try phone.account("pat@example.org")
        try phone.push(pat, email: "pat@example.org")
        phone.defaults.set(false, forKey: "focusedInbox")
        let engine = HandedEngine()
        engine.fail("push.import_registry")
        await engine.app(phone).startEngine()
        engine.fail(nil)
        let again = engine.app(phone)
        await again.startEngine()
        #expect(!again.handover.pending)
        let focused = await engine.settingsRequests().filter {
            $0["operation"]?.string == "settings.set" && $0["key"]?.string == "focused"
        }
        #expect(focused.count == 1)
    }

    /// The favourite folders come once the engine has the folders, by account and path; a sender
    /// always sorted into Other stays so; the calendars shown and the colours chosen are found
    /// again by where they are on their servers.
    @Test @MainActor func testHandoverCarriesFavoritesSendersAndCalendars() async throws {
        let phone = try OldPhone()
        let pat = try phone.account("pat@example.org")
        let account = pat.uuidString.lowercased()
        try phone.folder(pat, path: "Projects", favorite: true)
        try phone.folder(pat, path: "Old", favorite: false)
        try phone.senderOverride("Kim@example.org", "other")
        let work = try phone.calendar(pat, href: "/cal/pat/work/", name: "Work")
        _ = try phone.calendar(pat, href: "/cal/pat/home/", name: "Home")
        let key = UUID()
        try phone.subscription("Holidays", key: key, address: "https://cal.example.org/s3cret/holidays.ics")
        let holidays = try phone.subscribedCalendar(key: key)
        phone.defaults.set([work, holidays], forKey: SettingsKeys.shownCalendars)
        phone.defaults.set([String(work): 0xFF0000], forKey: SettingsKeys.calendarColors)

        let engine = HandedEngine()
        let folder = { (id: String, path: String) -> JSONValue in
            .object(["id": .string(id), "account": .string(account), "name": .string(path), "path": .string(path)])
        }
        engine.answer("mail.folders", with: [ScriptedEngine.result(.object([
            "folders": .array([folder("f1", "Projects"), folder("f2", "Old")])
        ]))])
        engine.calendars([
            "/cal/pat/work/": "k1", "/cal/pat/home/": "k2", "subscription:" + key.uuidString: "k3"
        ])
        let app = engine.app(phone)
        await app.startEngine()
        #expect(!app.handover.pending)

        let favorites = await engine.sent("mail.favorite")
        #expect(favorites.map(\.params) == [["folder": "f1", "on": "yes"]])
        let focus = await engine.sent("mail.focus")
        #expect(focus.map(\.params) == [["sender": "kim@example.org", "to": "other"]])
        let shown = phone.defaults.array(forKey: SettingsKeys.shownCalendars) as? [String]
        #expect(Set(shown ?? []) == ["k1", "k3"])
        let colors = phone.defaults.dictionary(forKey: SettingsKeys.calendarColors) as? [String: Int]
        #expect(colors == ["k1": 0xFF0000])

        // Nothing is set twice.
        await app.reloadEngineFolders()
        #expect(await engine.sent("mail.favorite").count == 1)
    }

    /// While some calendar shown on the old phone is not found yet (its account still syncing), the
    /// view is not narrowed to those found: a calendar the owner had shown is never hidden meanwhile.
    /// Once every one is found the view is the old one: as on the old phone, a calendar that was not
    /// there then (created since) is not in it.
    @Test @MainActor func theCalendarsShownWaitForEveryShownOneToBeFound() async throws {
        let phone = try OldPhone()
        let pat = try phone.account("pat@example.org")
        let work = try phone.calendar(pat, href: "/cal/pat/work/", name: "Work")
        let team = try phone.calendar(pat, href: "/cal/pat/team/", name: "Team")
        _ = try phone.calendar(pat, href: "/cal/pat/home/", name: "Home")
        phone.defaults.set([work, team], forKey: SettingsKeys.shownCalendars)

        let engine = HandedEngine()
        engine.answer("mail.folders", with: [ScriptedEngine.result(.object(["folders": .array([])]))])
        // Pat's account is there and has not synced: Team is on its way.
        engine.answer("accounts.list", with: [ScriptedEngine.result(.object(["accounts": .array([.object([
            "id": .string(pat.uuidString.lowercased()), "name": .string("Pat"), "address": .string("pat@example.org"),
            "provider": .string("standard"), "sync": .object(["state": .string("syncing"), "pending": .number(0)])
        ])])]))])
        engine.calendars(["/cal/pat/work/": "k1", "/cal/pat/home/": "k2"])
        let app = engine.app(phone)
        await app.startEngine()
        #expect(await !engine.sent("calendar.find").isEmpty)
        #expect(phone.defaults.array(forKey: SettingsKeys.shownCalendars) == nil)

        engine.calendars(["/cal/pat/work/": "k1", "/cal/pat/home/": "k2", "/cal/pat/team/": "k4"])
        await app.handover.applyCarry()
        let shown = phone.defaults.array(forKey: SettingsKeys.shownCalendars) as? [String]
        #expect(Set(shown ?? []) == ["k1", "k4"])
    }
}
