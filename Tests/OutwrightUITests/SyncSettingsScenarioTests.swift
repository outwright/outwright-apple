// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

/// A section a module registers, in the part it names.
@MainActor private final class FakeSection: SettingsSection {
    let part: SettingsPart
    init(_ part: SettingsPart) { self.part = part }
    func section() -> AnyView { AnyView(EmptyView()) }
    var settingsPart: SettingsPart { part }
}

/// A module's section that names no part.
@MainActor private final class PlainSection: SettingsSection {
    func section() -> AnyView { AnyView(EmptyView()) }
}

/// What the owner sets about syncing: how far back mail is kept and what is downloaded ahead (the
/// engine's own settings, per account and for the device), how each folder is synced and whether its
/// mail alerts, what Settings reads and how its parts are laid out. Anna has the folders Work and
/// Work/Kvitton.
@MainActor @Suite struct SyncSettingsScenarioTests {
    private typealias Key = MailSyncSettings.Key

    @Test(.scenario) func theSyncSettingsThroughAnOwnersSession() async throws {
        var madeAnna = ""
        var madeRules = ""
        let world = try await MailWorld.make { mail in
            madeAnna = await mail.addAccount("anna@example.org")
            let work = await mail.addFolder(madeAnna, "Work")
            madeRules = await mail.addFolder(madeAnna, "Kvitton", parent: work)
        }
        defer { world.close() }
        let (anna, rules) = (madeAnna, madeRules)
        let settings = MailSyncSettings(app: world.app, account: anna)

        try await step("nothing is shown before the engine answers, and the read waits for it") {
            #expect(MailSyncSettings(app: AppModel(), account: "a").select(.window) == nil)
            var id = ""
            let early = try await MailWorld.make(starts: false, prepare: { _ in }) { mail in id = await mail.addAccount("e@example.org") }
            defer { early.close() }
            let waiting = MailSyncSettings(app: early.app, account: id)
            let loading = Task { @MainActor in await waiting.load() }
            #expect(waiting.select(.window) == nil)
            await early.app.startEngine()
            _ = try await finished(loading, "the read after the engine")
            #expect(waiting.select(.window)?.value == "90")
        }
        try await step("the engine's values are shown, the choices in whole units") {
            await settings.load()
            #expect(settings.select(.window)?.value == "90" && settings.select(.window)?.choices.count == 10)
            #expect(settings.toggle(.fetchAhead) == true && settings.toggle(.onMobileData) == true)
            #expect(settings.select(.largestMessage)?.value == "10" && settings.select(.space)?.value == "2048")
            #expect(Key.allCases.allSatisfy { !settings.notSaved($0) })
            let window = try #require(settings.select(.window)).choices
            #expect(window.first { $0.value == "90" }?.amount == .days(90))
            #expect(window.first { $0.value == "365" }?.amount == .years(1))
            #expect(window.first { $0.value == "3650" }?.amount == .years(10))
            let space = try #require(settings.select(.space)).choices
            #expect(space.first { $0.value == "512" }?.amount == .megabytes(512))
            #expect(space.first { $0.value == "2048" }?.amount == .gigabytes(2))
            #expect(try #require(settings.select(.largestMessage)).choices.first { $0.value == "64" }?.amount == .megabytes(64))
            #expect(MailSyncSettings.choice("0", of: .window) == nil && MailSyncSettings.choice("abc", of: .space) == nil)
            #expect(MailSyncSettings.choice("-5", of: .largestMessage) == nil)
            #expect(MailSyncSettings.choice("99999999999999999999", of: .window) == nil)
        }
        try await step("a chosen window or switch is written for the account alone, and shown") {
            await settings.set(.window, to: "365")
            #expect(await world.mail.accountsFake.settings["sync_window_days.\(anna)"]?.string == "365")
            #expect(await world.mail.accountsFake.settings["sync_window_days"] == nil)
            #expect(settings.select(.window)?.value == "365" && !settings.notSaved(.window))
            await settings.set(.onMobileData, to: false)
            #expect(await world.mail.accountsFake.settings["fetch_ahead_metered.\(anna)"]?.bool == false)
            #expect(settings.toggle(.onMobileData) == false)
            await settings.set(.window, to: "90")
            await settings.set(.onMobileData, to: true)
        }
        try await step("a change made while the engine is suspended is sent as any other and shown as saved") {
            world.app.engineSuspended = true
            await settings.set(.window, to: "180")
            await settings.set(.onMobileData, to: false)
            #expect(settings.select(.window)?.value == "180" && settings.toggle(.onMobileData) == false)
            #expect(!settings.notSaved(.window) && !settings.notSaved(.onMobileData))
            #expect(await world.mail.accountsFake.settings["sync_window_days.\(anna)"]?.string == "180")
            world.app.engineSuspended = false
            await settings.set(.window, to: "90")
            await settings.set(.onMobileData, to: true)
        }
        try await step("a value the engine rejects or declines is not kept, and a refusal is shown for the setting it was for") {
            await settings.set(.space, to: "3000")
            let asked = await world.engine.settingsRequests.last
            #expect(asked?["key"]?.string == "fetch_ahead_total_mb" && asked?["value"]?.string == "3000")
            #expect(settings.notSaved(.space) && settings.select(.space)?.value == "2048")
            #expect(await world.mail.accountsFake.settings["fetch_ahead_total_mb"] == nil)
            await world.mail.changeAccounts { $0.refusedSettings["fetch_ahead.\(anna)"] = "declined" }
            await settings.set(.fetchAhead, to: false)
            #expect(settings.notSaved(.fetchAhead) && settings.toggle(.fetchAhead) == true)
            await world.mail.changeAccounts { $0.refusedSettings = [:] }
            await settings.set(.window, to: "45")
            #expect(settings.notSaved(.window) && !settings.notSaved(.onMobileData))
            await settings.set(.window, to: "30")
            #expect(!settings.notSaved(.window) && settings.select(.window)?.value == "30")
            await settings.set(.window, to: "90")
        }
        try await step("an earlier answer landing late leaves the later choice, and a failure leaves another change in flight") {
            let held = TestGate()
            defer { held.open() }
            let mail = world.mail
            await world.engine.setSettingsScript { request in
                if request["value"]?.string == "365" || request["value"]?.string == "5120" { await held.wait() }
                return await mail.settingsAnswer(request)
            }
            let first = Task { await settings.set(.window, to: "365") }
            try await world.until { await world.engine.settingsRequests.contains { $0["value"]?.string == "365" } }
            await settings.set(.window, to: "30")
            held.open()
            _ = try await finished(first, "the early change")
            #expect(settings.select(.window)?.value == "30")
            let again = TestGate()
            defer { again.open() }
            await world.engine.setSettingsScript { request in
                if request["value"]?.string == "5120" { await again.wait() }
                return await mail.settingsAnswer(request)
            }
            let space = Task { await settings.set(.space, to: "5120") }
            try await world.until { await world.engine.settingsRequests.contains { $0["value"]?.string == "5120" } }
            await settings.set(.window, to: "45")
            #expect(settings.select(.space)?.value == "5120")
            again.open()
            _ = try await finished(space, "the space change")
            #expect(settings.select(.space)?.value == "5120")
            await world.engine.setSettingsScript { request in await mail.settingsAnswer(request) }
            await settings.set(.window, to: "90")
        }
        try await step("a value changed elsewhere is shown when read again, even one outside the choices") {
            await world.mail.changeAccounts { $0.settings["fetch_ahead_total_mb"] = .string("4096") }
            await settings.load()
            #expect(settings.select(.space)?.value == "4096")
            await world.mail.changeAccounts { $0.settings["sync_window_days.\(anna)"] = .string("45") }
            await settings.load()
            let window = try #require(settings.select(.window))
            #expect(window.value == "45")
            #expect(window.choices.map(\.value) == ["7", "14", "30", "45", "60", "90", "180", "365", "730", "1825", "3650"])
            await world.mail.changeAccounts { $0.settings["sync_window_days.\(anna)"] = .string("90") }
        }
        try await step("a value kept by an earlier version is every account's until it has its own") {
            let (cy, di) = (await world.mail.addAccount("cy@example.org"), await world.mail.addAccount("di@example.org"))
            await world.mail.changeAccounts { $0.settings["sync_window_days"] = .string("45") }
            let first = MailSyncSettings(app: world.app, account: cy)
            let second = MailSyncSettings(app: world.app, account: di)
            await first.load()
            await second.load()
            #expect(first.select(.window)?.value == "45" && second.select(.window)?.value == "45")
            await first.set(.window, to: "7")
            await second.load()
            #expect(first.select(.window)?.value == "7" && second.select(.window)?.value == "45")
            await world.mail.changeAccounts { $0.settings["sync_window_days"] = nil }
        }
        try await step("an account turned off keeps its sync settings, and the space for downloaded mail is the device's") {
            let ed = await world.mail.addAccount("ed@example.org")
            await world.app.reloadEngineAccounts()
            try await world.app.settings.setAccountOff(ed, off: true)
            #expect(!world.app.engineAccounts.contains { $0.id == ed })
            let off = MailSyncSettings(app: world.app, account: ed)
            await off.load()
            #expect(off.select(.window)?.value == "90")
            await off.set(.window, to: "30")
            try await world.app.settings.setAccountOff(ed, off: false)
            let again = MailSyncSettings(app: world.app, account: ed)
            await again.load()
            #expect(again.select(.window)?.value == "30")
            let device = MailSyncSettings(app: world.app)
            await device.load()
            await device.set(.space, to: "5120")
            #expect(await world.mail.accountsFake.settings["fetch_ahead_total_mb"]?.string == "5120")
            await settings.load()
            #expect(settings.select(.space)?.value == "5120")
            #expect(await world.mail.accountsFake.settings["fetch_ahead_total_mb.\(anna)"] == nil, "no account in its key")
            await device.set(.space, to: "2048")
        }
        try await step("a page of an account removed while it is open goes with it") {
            let open = SettingsPath.opening(account: "a")
            #expect(open == [.part(.accounts), .account("a")], "back from the account goes to Accounts")
            #expect(SettingsPath.keeping(open, held: ["b"]) == [.part(.accounts)])
            #expect(SettingsPath.keeping(open, held: ["a", "b"]) == open)
            #expect(SettingsPath.keeping([.part(.general)], held: []) == [.part(.general)])
            #expect(SettingsPath.opening(account: nil).isEmpty)
        }

        let folders = FolderSyncModel(app: world.app, account: anna)
        try await step("the folders are listed as their tree, with how each is synced, and the inbox is fixed") {
            await folders.load()
            let names = folders.rows.map(\.folder.name)
            #expect(names.first == "INBOX")
            let work = try #require(names.firstIndex(of: "Work"))
            #expect(names[work + 1] == "Kvitton" && folders.rows[work + 1].depth == 1)
            #expect(folders.rows.first { $0.folder.name == "Sent" }?.folder.sync == .kept)
            #expect(folders.rows.first { $0.folder.name == "Kvitton" }?.folder.sync == .onOpen)
            #expect(folders.rows.first { $0.folder.kind == .inbox }?.isFixed == true && folders.rows.filter(\.isFixed).count == 1)
        }
        try await step("a change shows the engine's answer, and too many alerts shows why") {
            await folders.set(rules, alerts: true)
            await folders.set(rules, mode: .kept)
            let row = try #require(folders.rows.first { $0.id == rules })
            #expect(row.folder.alerts && row.folder.sync == .kept)
            #expect(await world.mail.folders.first { $0.id == rules }?.alerts == true)
            #expect(!folders.notSaved.contains(rules) && !folders.tooManyAlerts)
            for index in 0..<10 {
                let id = await world.mail.addFolder(anna, "Rule \(index)")
                await world.mail.setAlerts(id, true)
            }
            let more = await world.mail.addFolder(anna, "One too many")
            await folders.load()
            await folders.set(more, alerts: true)
            #expect(folders.rows.first { $0.id == more }?.folder.alerts == false && folders.tooManyAlerts)
        }
        try await step("push that covers the inbox alone is said") {
            #expect(!folders.pushCoversInboxOnly)
            await world.mail.setPush(anna, enabled: true, coversFolders: false)
            await folders.load()
            #expect(folders.pushCoversInboxOnly)
            await world.mail.setPush(anna, enabled: true)
            await folders.load()
            #expect(!folders.pushCoversInboxOnly)
        }
        try await step("what cannot be read is told apart from an empty answer") {
            let subscriptions = await world.app.settings.readSubscriptions()
            let writable = await world.app.settings.writableCalendars()
            #expect(subscriptions != nil && writable != nil)
            await world.mail.fail("calendar.list")
            #expect(await world.app.settings.readSubscriptions() == nil)
            #expect(await world.app.settings.writableCalendars() == nil)
            await world.mail.succeed("calendar.list")
            let failing = ScriptedEngine { request, _ in
                switch request.command {
                case "accounts.addresses": [ScriptedEngine.error("server_failed")]
                default: [ScriptedEngine.result(.object(["addresses": .array([]), "fromServer": .bool(false)]))]
                }
            }
            let client = EngineClient(connection: failing, name: "test", version: "1")
            _ = try await client.start()
            let addresses = SenderAddressesModel(account: "a1", client: client)
            await addresses.load()
            #expect(addresses.readFailed)
            await world.engine.setSettingsScript { _ in ScriptedEngine.settingsRefusal("server_failed") }
            let broken = MailSyncSettings(app: world.app, account: anna)
            await broken.load()
            #expect(broken.readFailed)
        }
    }

    @Test(.scenario) func theMacsSettingsGoBackAndForward() {
        var history = PageHistory<String>()
        #expect(!history.canGoBack && !history.canGoForward)
        // Into an account, then its addresses: ‹ is offered, › is not.
        history.open("account")
        history.open("addresses")
        #expect(history.path == ["account", "addresses"] && history.canGoBack && !history.canGoForward)
        // Back to the account, and back to the part's page: › brings each again, in order.
        history.back()
        history.back()
        #expect(history.path.isEmpty && !history.canGoBack && history.canGoForward)
        history.forward()
        #expect(history.path == ["account"] && history.canGoForward)
        history.forward()
        #expect(history.path == ["account", "addresses"] && !history.canGoForward)
        // A new page after going back drops what was ahead.
        history.back()
        history.open("servers")
        #expect(history.path == ["account", "servers"] && !history.canGoForward)
        // A page that closes itself (a removed account) is gone: › never brings it back.
        history.shown(["account"])
        #expect(history.path == ["account"] && !history.canGoForward)
        history.open("folders")
        history.back()
        #expect(history.canGoForward)
        history.shown([])
        #expect(history.path.isEmpty && !history.canGoForward)
        // Another part starts afresh.
        history.reset()
        #expect(history == PageHistory<String>())
        history.back()
        history.forward()
        #expect(history.path.isEmpty)
    }

    @Test(.scenario) func theSettingsPartsAreLaidOut() {
        let phone = SettingsLayout(sections: [FakeSection(.commandLine)], platform: .phone)
        #expect(phone.parts == [.general, .accounts, .devices, .about])
        let mac = SettingsLayout(sections: [FakeSection(.commandLine)], platform: .mac)
        #expect(mac.parts == [.general, .accounts, .devices, .commandLine, .about])
        #expect(SettingsLayout(sections: [], platform: .mac).parts == [.general, .accounts, .devices, .about])
        // Help is the phone's, before About; the Mac has its Help menu.
        #expect(
            SettingsLayout(sections: [], platform: .phone, help: true).parts == [.general, .accounts, .devices, .help, .about])
        #expect(!SettingsLayout(sections: [], platform: .mac, help: true).parts.contains(.help))
        // Advanced, once it has rows: an account's advanced setting.
        for platform in [SettingsPlatform.phone, .mac] {
            #expect(
                SettingsLayout(sections: [FakeSection(.commandLine)], platform: platform, advanced: true).parts.contains(.advanced))
        }
        let sections: [any SettingsSection] = [FakeSection(.about), PlainSection(), FakeSection(.devices), FakeSection(.about)]
        for platform in [SettingsPlatform.phone, .mac] {
            let layout = SettingsLayout(sections: sections, platform: platform)
            #expect(layout.sections(in: .about) == [0, 3] && layout.sections(in: .devices) == [2])
            #expect(layout.sections(in: .general) == [1], "a section that names no part goes with the general settings")
            var placed: [Int] = []
            for part in layout.parts { placed += layout.sections(in: part) }
            #expect(placed.sorted() == Array(sections.indices))
        }
        let account = { (id: String, provider: String, off: Bool) in
            var account = EngineAccount(
                id: id, name: id, address: "\(id)@example.org", provider: provider, sync: AccountSync(state: nil, pending: 0))
            account.off = off
            return account
        }
        let accounts = [account("a", "standard", false), account("b", "microsoft", false), account("c", "standard", true)]
        #expect(AdvancedAccounts.listed(accounts, settings: [FakeAdvanced()]).map(\.id) == ["a"])
        #expect(AdvancedAccounts.listed(accounts, settings: []).isEmpty)
    }
}

/// An advanced setting offered for the standard provider's accounts.
@MainActor private final class FakeAdvanced: AdvancedAccountSetting {
    func offers(_ account: EngineAccount) -> Bool { account.provider == "standard" }
    func section(for account: EngineAccount) -> AnyView { AnyView(EmptyView()) }
}
