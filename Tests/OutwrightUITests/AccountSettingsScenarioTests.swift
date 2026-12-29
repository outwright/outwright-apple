// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// What the engine answers for the sender addresses of an account.
private actor FakeAddresses {
    var list: [JSONValue] = []
    var refuse: [String: (code: Double, text: String)] = [:]

    func setRefused(_ address: String, code: Double, text: String) { refuse[address] = (code, text) }

    func script(_ request: CommandRequest) -> [JSONValue] {
        let p = request.params
        switch request.command {
        case "accounts.addresses":
            return [ScriptedEngine.result(.object(["addresses": .array(list)]))]
        case "accounts.addresses.suggest":
            return [ScriptedEngine.result(.object([
                "addresses": .array([.object(["address": .string("sales@example.org"), "name": .string("Sales")])]),
                "fromServer": .bool(true)
            ]))]
        case "accounts.addresses.add":
            let address = p["address"] ?? ""
            if let refused = refuse[address] {
                return [ScriptedEngine.error("refused", "refused",
                    payload: .object(["code": .number(refused.code), "text": .string(refused.text)]))]
            }
            list.append(.object(["address": .string(address), "name": .string(p["name"] ?? "")]))
            return [ScriptedEngine.result(.object(["addresses": .array(list)]))]
        case "accounts.addresses.update":
            list = [.object([
                "address": .string(p["address"] ?? ""), "name": .string(p["name"] ?? ""),
                "signature": .string(p["signature"] ?? ""), "ownSignature": .bool(p["own_signature"] == "yes")
            ])]
            return [ScriptedEngine.result(.object(["addresses": .array(list)]))]
        case "accounts.addresses.remove":
            list = []
            return [ScriptedEngine.result(.object(["addresses": .array([])]))]
        default:
            return [ScriptedEngine.error("unknown_command")]
        }
    }
}

/// An account over its life on the engine: names and signature, password, the calendars' and
/// contacts' sides, sender addresses, turning it off, resetting and removing it, and the calendar
/// feeds. The screens say what the engine answered; the engine decides the rest.
@MainActor @Suite struct AccountSettingsScenarioTests {
    private var push: (AppModel) -> Void {
        { $0.push.support = PushSupport(askPermission: { true }, registerForRemote: {}) }
    }

    @Test(.scenario) func anAccountOverItsLife() async throws {
        var (made, other) = ("", "")
        let world = try await MailWorld.make(prepare: push) { mail in
            made = await mail.addAccount("anna@example.org")
            other = await mail.addAccount("bo@example.org")
            let (a, b) = (made, other)
            await mail.changeAccounts {
                $0.settings["signature.\(a)"] = .string("Anna")
                $0.settings["signature.\(b)"] = .string("Bo")
                $0.change(a) {
                    $0.cardDAV = "https://dav.example.org/card/"
                    $0.calDAV = "https://dav.example.org/cal/"
                    $0.jmapOffered = true
                }
            }
            await mail.block("x@example.org", on: a)
            await mail.block("y@example.org", on: b)
        }
        defer { world.close() }
        let (anna, bo) = (made, other)
        let app = world.app
        await app.reloadAccountDetails()

        try await step("the engine keeps the phone's default signature once, and a signature belongs to its account") {
            let told = await world.engine.settingsRequests.filter { $0["operation"]?.string == "settings.set" }
            #expect(told.map { $0["key"]?.string } == ["default_signature"])
            #expect(await app.settings.signature(of: anna) == "Anna")
            let draft = SignatureDraft(app: app, account: bo)
            await draft.load()
            #expect(draft.account == bo && draft.text == "Bo")
            try await app.settings.setSignature("Anna\nExempel AB", for: anna)
            let sets = await world.engine.settingsRequests.filter { $0["key"]?.string == "signature.\(anna)" }
            #expect(sets.compactMap { $0["value"]?.string } == ["Anna\nExempel AB"])
            #expect(await app.settings.signature(of: anna) == "Anna\nExempel AB")
            let blocked = BlockedSendersModel(app: app, account: bo)
            await blocked.load()
            #expect(blocked.sections.map(\.account) == [bo] && blocked.sections.first?.senders.map(\.address) == ["y@example.org"])
        }
        try await step("a new name goes to the engine and shows, and mail is written under the sender name") {
            try await app.settings.updateAccount(anna, AccountNames(name: "Work"))
            try await app.settings.updateAccount(anna, AccountNames(senderName: "Anna Lind", initials: "AL"))
            let updates = await world.commands("accounts.set").map(\.params)
            #expect(updates == [["account": anna, "name": "Work"], ["account": anna, "sender_name": "Anna Lind", "initials": "AL"]])
            let account = try #require(app.engineAccounts.first { $0.id == anna })
            #expect(account.name == "Work" && account.senderName == "Anna Lind" && account.initials == "AL")
            #expect(app.composeAccounts.first { $0.id == anna }?.name == "Anna Lind")
        }
        try await step("a password the servers refuse is said so, and the engine's failures are told as the screens tell them") {
            await #expect(throws: AccountSettingsError.refused) { try await app.settings.changePassword("wrong", for: anna) }
            try await app.settings.changePassword("secret", for: anna)
            #expect(await world.commands("accounts.set").compactMap { $0.params["password"] } == ["wrong", "secret"])
            await world.mail.changeAccounts { $0.failing["accounts.set"] = "server_failed" }
            await #expect(throws: AccountSettingsError.unreachable) {
                try await app.settings.updateAccount(anna, AccountNames(name: "Work"))
            }
            await world.mail.changeAccounts { $0.failing["accounts.set"] = "not_found" }
            await #expect(throws: AccountSettingsError.notSaved) {
                try await app.settings.setDAVAddresses(calDAV: "https://dav.example.org/", cardDAV: nil, for: anna)
            }
            await world.mail.changeAccounts { $0.failing = [:] }
        }
        try await step("a parked address is answered, a typed one goes trimmed, and a refused one is not saved") {
            await world.mail.changeAccounts { $0.change(bo) { $0.cardDAVWaiting = "https://dav.elsewhere.example/" } }
            await app.reloadAccountDetails()
            #expect(app.attention(for: bo).map(\.id) == ["dav.contactsHost"])
            #expect(await app.settings.answerFoundDAVAddress(.contacts, yes: true, for: bo))
            #expect(await world.commands("accounts.dav_confirm").last?.params == ["account": bo, "kind": "contacts", "yes": "yes"])
            #expect(await world.commands("sync.refresh").last?.params == ["area": "contacts", "account": bo])
            #expect(app.accountDetails[bo]?.contacts.address == "https://dav.elsewhere.example/")
            #expect(app.attention(for: bo).isEmpty)
            try await app.settings.setDAVAddresses(calDAV: "  https://dav.example.org/other/ ", cardDAV: nil, for: anna)
            #expect(await world.commands("accounts.set").last?.params == ["account": anna, "caldav": "https://dav.example.org/other/"])
            await #expect(throws: AccountSettingsError.notSaved) {
                try await app.settings.setDAVAddresses(calDAV: nil, cardDAV: "http://dav.example.org/", for: anna)
            }
        }
        try await step("a side is switched on at once, and off only after the unsent changes are counted and agreed") {
            #expect(await app.settings.switchDAV(.calendars, on: true, for: anna) == .done)
            #expect(await world.commands("sync.refresh").last?.params == ["area": "calendars", "account": anna])
            await world.mail.changeContacts { $0.pending[anna] = 2 }
            #expect(await app.settings.switchDAV(.contacts, on: false, for: anna) == .asks(unsent: 2))
            #expect(await app.settings.unsentChanges(.contacts, of: anna) == 2)
            #expect(await app.settings.switchDAV(.contacts, on: false, for: anna, confirmed: true) == .done)
            await world.mail.fail("calendar.pending")
            #expect(await app.settings.switchDAV(.calendars, on: false, for: anna) == .notSaved)
            await world.mail.succeed("calendar.pending")
            await world.mail.changeAccounts { $0.refusedSettings["carddav.\(anna)"] = "accounts_failed" }
            #expect(await app.settings.switchDAV(.contacts, on: true, for: anna) == .notSaved)
            await world.mail.changeAccounts { $0.refusedSettings = [:] }
            await world.mail.changeContacts { $0.pending = [:] }
        }
        try await step("the servers screen saves only what changed, asks before blanking a side with unsent changes, and answers back each side in turn") {
            try await app.settings.setDAVOn(.contacts, true, for: anna)
            await app.reloadAccountDetails()
            await world.mail.changeAccounts { $0.change(anna) { $0.calDAV = "https://dav.example.org/cal/"; $0.cardDAV = "https://dav.example.org/card/"; $0.calDAVOff = false; $0.cardDAVOff = false } }
            await app.reloadAccountDetails()
            let model = ServerSettingsModel(app: app, account: try #require(app.engineAccounts.first { $0.id == anna }))
            #expect(model.cardDAV == "https://dav.example.org/card/" && !model.isBlanking)
            let before = await world.commands("accounts.set").count
            model.cardDAV = "  https://dav.example.org/card/ "
            #expect(await model.saveCardDAV() == false)
            #expect(await world.commands("accounts.set").count == before)
            await world.mail.changeAccounts { $0.unsent[anna] = (1, 1) }
            model.cardDAV = ""
            model.calDAV = ""
            #expect(await model.leave() == false)
            #expect(model.isConfirmingCardDAVOff && !model.isConfirmingCalDAVOff && model.unsentContacts == 1)
            #expect(await model.confirmOff(.contacts) == false)
            #expect(model.isConfirmingCalDAVOff)
            #expect(await model.confirmOff(.calendars) == true)
            #expect(app.accountDetails[anna]?.contacts.isOff == true)
            await world.mail.fail("accounts.set")
            model.calDAV = "https://dav.example.org/moved/"
            #expect(await model.saveCalDAV() == false)
            #expect(model.notSaved)
            await world.mail.succeed("accounts.set")
            await world.mail.changeAccounts { $0.unsent = [:] }
        }
        try await step("Use JMAP shows only where offered, shows the owner's choice at once, and goes back when refused") {
            await world.mail.changeAccounts { $0.change(bo) { $0.jmapOffered = false } }
            await app.reloadAccountDetails()
            let plain = ServerSettingsModel(app: app, account: try #require(app.engineAccounts.first { $0.id == bo }))
            #expect(!plain.showsUseJMAP)
            let model = ServerSettingsModel(app: app, account: try #require(app.engineAccounts.first { $0.id == anna }))
            #expect(model.showsUseJMAP && model.useJMAP)
            let sent = model.chooseUseJMAP(false)
            #expect(!model.useJMAP)
            await sent.value
            #expect(await world.commands("accounts.set").last?.params["use_jmap"] == "no")
            await world.mail.fail("accounts.set")
            let refused = model.chooseUseJMAP(true)
            #expect(model.useJMAP)
            await refused.value
            #expect(!model.useJMAP && model.notSaved)
            await world.mail.succeed("accounts.set")
        }
        try await step("sender addresses are added from the server's list, refused with the server's words, changed and removed, each change told on") {
            let fake = FakeAddresses()
            let engine = ScriptedEngine { request, _ in await fake.script(request) }
            let client = EngineClient(connection: engine, name: "test", version: "1")
            _ = try await client.start()
            let told = Count()
            let model = SenderAddressesModel(account: "a1", client: client, changed: { told.add() })
            await model.load()
            #expect(model.suggested.map(\.address) == ["sales@example.org"])
            #expect(await model.add(address: "sales@example.org", name: "Sales", fromServer: true))
            #expect(model.addresses.map(\.address) == ["sales@example.org"] && model.suggested.isEmpty)
            #expect(await engine.commands.first { $0.command == "accounts.addresses.add" }?.params["from_server"] == "yes")
            await fake.setRefused("info@example.org", code: 553, text: "5.7.1 Sender not allowed")
            #expect(!(await model.add(address: "info@example.org", name: "", fromServer: false)))
            #expect(model.failure == .refused("553 5.7.1 Sender not allowed") && model.addresses.count == 1)
            model.startAdding()
            #expect(model.failure == nil)
            let own = EngineSenderAddress(address: "sales@example.org", name: "Info", signature: "-- I", ownSignature: true)
            #expect(await model.update(own))
            #expect(model.addresses.first?.ownSignature == true && model.addresses.first?.name == "Info")
            await model.remove("sales@example.org")
            #expect(model.addresses.isEmpty && told.value == 3)
        }
        try await step("turning an account off hides it at once, a refusal brings it back, unsent work keeps it on") {
            await world.mail.hold("accounts.set_off")
            let turning = Task { try await app.settings.setAccountOff(bo, off: true) }
            defer { Task { await world.mail.release("accounts.set_off") } }
            try await world.mail.whenHeld("accounts.set_off")
            #expect(app.engineAccounts.map(\.id) == [anna] && app.heldAccounts.map(\.id) == [anna, bo])
            await world.mail.release("accounts.set_off")
            try await finished(turning).get()
            #expect(app.heldAccounts.first { $0.id == bo }?.off == true)
            try await app.settings.setAccountOff(bo, off: false)
            #expect(app.engineAccounts.map(\.id) == [anna, bo])

            await world.mail.fail("accounts.set_off", code: "accounts.set_off_failed")
            await #expect(throws: AccountSettingsError.notSaved) { try await app.settings.setAccountOff(bo, off: true) }
            #expect(app.engineAccounts.contains { $0.id == bo })
            await world.mail.fail("accounts.set_off", code: "unsent_work")
            await #expect(throws: AccountSettingsError.unsentWork) { try await app.settings.setAccountOff(bo, off: true) }
            await world.mail.succeed("accounts.set_off")
        }
        try await step("the account in view gives way to every Inbox, and every account off is not no account") {
            await app.reloadEngineFolders()
            app.open(await world.mail.folder(anna, .inbox))
            try await app.settings.setAccountOff(anna, off: true)
            #expect(app.scope == .allAccounts)
            try await app.settings.setAccountOff(bo, off: true)
            #expect(app.everyAccountOff && app.heldAccounts.count == 2)
            app.setup.setupFileClosed(inbox: nil)
            #expect(!app.isAddingAccount)
            app.showSettings(account: anna)
            #expect(app.settingsPlace?.account == anna)
            try await app.settings.setAccountOff(anna, off: false)
            try await app.settings.setAccountOff(bo, off: false)
        }
        try await step("resetting keeps the account and reloads its folders, and holds remove and reset until done") {
            // Anna synced once already: her Inbox is listed.
            let synced: (String) -> JSONValue = { state in
                .object(["account": .string(anna), "state": .string(state), "pending": .number(0)])
            }
            await world.engine.broadcast("sync", synced("synced"))
            let defaults = try #require(UserDefaults(suiteName: "reset-\(UUID().uuidString)"))
            let inbox = InboxModel(app: app, scope: .folder(await world.mail.folder(anna, .inbox)), defaults: defaults)
            await inbox.settled()
            let beforeReset = await world.commands("mail.list").count
            await world.mail.hold("accounts.reset")
            let listed = await world.commands("mail.folders").count
            let resetting = Task { try await app.settings.resetAccount(anna) }
            try await world.mail.whenHeld("accounts.reset")
            #expect(app.settings.reset?.account == anna)
            await #expect(throws: AccountSettingsError.notSaved) { try await app.settings.resetAccount(anna) }
            await #expect(throws: AccountSettingsError.notSaved) { try await app.settings.removeAccount(bo) }
            await world.mail.release("accounts.reset")
            try await finished(resetting).get()
            #expect(await world.commands("accounts.reset").count == 1)
            #expect(await world.commands("accounts.remove").isEmpty)
            #expect(await world.commands("mail.folders").count > listed)
            #expect(app.settings.reset == nil)
            #expect(app.engineAccounts.map(\.id) == [anna, bo])
            // The mail a reset brings back is not told as new mail: her Inbox is read as the reset ends,
            // and again once the reset's sync, a first sync again, ends.
            try await waitUntilAsync("the Inbox read as the reset ended") {
                await world.commands("mail.list").count > beforeReset
            }
            await inbox.settled()
            let read = await world.commands("mail.list").count
            await world.engine.broadcast("sync", synced("syncing"))
            await world.engine.broadcast("sync", synced("synced"))
            try await waitUntilAsync("the Inbox read again after the reset's sync") {
                await world.commands("mail.list").count > read
            }
            await inbox.settled()
            await world.mail.fail("accounts.reset")
            await #expect(throws: AccountSettingsError.notSaved) { try await app.settings.resetAccount(anna) }
            #expect(app.settings.reset == nil)
            await world.mail.succeed("accounts.reset")
        }
        try await step("removing an account switches its push off first, names it until it is gone, and goes on when push will not go off") {
            await world.mail.hold("accounts.remove")
            let removing = Task { try await app.settings.removeAccount(anna) }
            try await world.mail.whenHeld("accounts.remove")
            #expect(app.settings.removal?.account == anna)
            await world.mail.release("accounts.remove")
            try await finished(removing).get()
            let order = await world.engine.commands.map(\.command).filter { $0 == "push.disable" || $0 == "accounts.remove" }
            #expect(order == ["push.disable", "accounts.remove"])
            #expect(await world.commands("push.disable").allSatisfy { $0.params["wait"] == "no" })
            #expect(app.settings.removal == nil && app.engineAccounts.map(\.address) == ["bo@example.org"])
            #expect(app.scope == .allAccounts)
            await world.mail.fail("push.disable", code: "push_refused")
            await world.mail.addPending(bo, kind: "send", message: "m1")
            let asked = await world.commands("accounts.set_off").count
            await #expect(throws: AccountSettingsError.unsentWork) { try await app.settings.setAccountOff(bo, off: true) }
            #expect(await world.commands("accounts.set_off").count == asked, "refused before the engine is asked")
            #expect(await app.settings.unsentWork(of: bo)?.messages == 1)
            try await app.settings.removeAccount(bo)
            #expect(app.engineAccounts.isEmpty)
        }
    }

    @Test(.scenario) func aRemovalCutOffIsFinishedWhenTheEngineAnswersAgain() async throws {
        var (made, other) = ("", "")
        let world = try await MailWorld.make(prepare: push) { mail in
            made = await mail.addAccount("anna@example.org")
            other = await mail.addAccount("bo@example.org")
            let id = made
            await mail.changeAccounts { $0.cutRemovals.insert(id) }
        }
        defer { world.close() }
        let (anna, bo) = (made, other)
        let app = world.app

        try await step("a removal the app was cut off in leaves the account leaving, and finishes when the engine answers again") {
            try await app.settings.removeAccount(anna)
            #expect(app.engineAccounts.map(\.address) == ["bo@example.org"])
            #expect(app.engineLeaving.map(\.id) == [anna])
            #expect(app.engineLeaving.first?.progress == RemoveProgress(deleted: 100, total: 1000))
            app.engineAnsweredAgain()
            try await waitUntil("the removal finished") { app.engineLeaving.isEmpty && app.settings.removal == nil }
            #expect(await world.commands("accounts.remove").map { $0.params["id"] } == [anna, anna])
        }
        try await step("a removal cut off by the app being suspended is no failure") {
            await world.mail.changeAccounts { $0.cutRemovals.insert(bo) }
            await world.mail.hold("accounts.remove")
            let removing = Task { try await app.settings.removeAccount(bo) }
            try await world.mail.whenHeld("accounts.remove")
            app.engineSuspended = true
            await world.mail.release("accounts.remove")
            try await finished(removing).get()
            app.engineSuspended = false
            app.engineAnsweredAgain()
            try await waitUntil("the removal finished") {
                app.engineLeaving.isEmpty && app.engineAccounts.isEmpty && app.settings.removal == nil
            }
        }
    }

    @Test(.scenario) func theCalendarFeedsAndTheDefaultCalendar() async throws {
        let world = try await feedWorld()
        defer { world.close() }
        let settings = world.app.settings

        try await step("a feed is checked trimmed, added with its name and colour, renamed and recoloured") {
            let preview = try await settings.checkSubscription(" \(feedAddress) ")
            #expect(preview == SubscriptionPreview(name: "Work", events: 3))
            let calendar = try await settings.addSubscription(feedAddress, name: "Jobb", color: 0x2E9E6B)
            #expect(await world.commands("subscriptions.add").map(\.params) == [["address": feedAddress, "name": "Jobb", "color": "#2E9E6B"]])
            let held = try #require(await settings.subscriptions().first)
            #expect(held.id == calendar && held.name == "Jobb" && held.subscribed)
            let changed = try await settings.updateSubscription(calendar, name: "Ett", color: 0x112233)
            #expect(changed.name == "Ett" && changed.colorValue == 0x112233)
        }
        try await step("a feed that fails says why, and a refused removal keeps the feed") {
            await #expect(throws: SubscriptionAddError.failed(.unreachable)) {
                try await settings.checkSubscription("https://example.org/gone.ics")
            }
            await #expect(throws: SubscriptionAddError.badAddress) { try await settings.checkSubscription("http://example.org/c.ics") }
            let calendar = try #require(await settings.subscriptions().first).id
            await world.mail.changeCalendar { $0.failing["subscriptions.remove"] = "server_failed" }
            await #expect(throws: SubscriptionAddError.store) { try await settings.removeSubscription(calendar) }
            #expect(await settings.subscriptions().count == 1)
            await world.mail.changeCalendar { $0.failing = [:] }
            try await settings.removeSubscription(calendar)
            #expect(await settings.subscriptions().isEmpty)
        }
        try await step("the add sheet needs a check of the address as it stands before it saves") {
            let model = SubscriptionAddModel(app: world.app)
            model.address = "ftp://example.org/c.ics"
            await model.check()
            #expect(model.state == .failed(.badAddress))
            model.address = feedAddress
            model.name = "Mine"
            #expect(await model.save() == nil)
            await model.check()
            #expect(model.state == .checked(SubscriptionPreview(name: "Work", events: 3)) && model.name == "Mine")
            model.address = feedAddress + "x"
            #expect(model.state == .editing)
            model.address = feedAddress
            await world.mail.hold("subscriptions.preview")
            let checking = Task { await model.check() }
            try await world.mail.whenHeld("subscriptions.preview")
            model.address = feedAddress + "b"
            await world.mail.release("subscriptions.preview")
            await checking.value
            #expect(model.state == .editing)
            #expect(await model.save() == nil)
            model.address = feedAddress
            await model.check()
            #expect(await model.save() != nil)
            #expect(await settings.subscriptions().count == 1)
        }
    }
}
