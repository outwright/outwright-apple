// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightUI

private let work = "6f1c2e4a-8b3d-4c5e-9f20-1a2b3c4d5e6f"
private let home = "0b5d7e2c-1a3f-4e6d-8c9b-2f1e3d4c5b6a"

private func account(_ id: String, _ name: String, state: String = "synced") -> JSONValue {
    .object([
        "id": .string(id), "name": .string(name), "address": .string("\(name.lowercased())@example.org"),
        "provider": .string("standard"), "sync": .object(["state": .string(state), "pending": .number(0)])
    ])
}

/// An engine that lists the accounts given and answers the rest with nothing.
private func engine(_ accounts: [JSONValue]) -> ScriptedEngine {
    ScriptedEngine { request, _ in
        switch request.command {
        case "accounts.list": [ScriptedEngine.result(.object(["accounts": .array(accounts)]))]
        case "sync.zone_changed": [ScriptedEngine.result(.object(["zone": .string(request.params["zone"] ?? "")]))]
        case "sync.refresh": [ScriptedEngine.result(.object(["accounts": .array([])]))]
        default: [ScriptedEngine.result(.object([:]))]
        }
    }
}

/// An engine whose push renewals answer as given.
private func renewing(deferred: Bool, retryAt: String? = nil) -> ScriptedEngine {
    var answer: [String: JSONValue] = ["deferred": .bool(deferred)]
    if let retryAt { answer["retry_at"] = .string(retryAt) }
    let renewed = answer
    return ScriptedEngine { request, _ in
        switch request.command {
        case "push.renew": [ScriptedEngine.result(.object(renewed))]
        case "accounts.list": [ScriptedEngine.result(.object(["accounts": .array([])]))]
        default: [ScriptedEngine.result(.object([:]))]
        }
    }
}

@MainActor private func app(_ engine: ScriptedEngine, host: FakeEngineHost = FakeEngineHost()) -> AppModel {
    AppModel(client: AppModel.engineClient(engine), host: host)
}

@MainActor private final class ListWatch: MailListener {
    private(set) var answered = 0
    func mailChanged(_ change: MailBroadcast) {}
    func foldersChanged(account: String) {}
    func engineStarted() { answered += 1 }
}

/// The app's model over the engine: its start (what waits for what), accounts and their first
/// sync, going to the background and coming back, the network, push renewal, an engine that goes
/// and comes again, and what the model keeps when its answers arrive out of order.
@MainActor @Suite struct AppModelScenarioTests {
    @Test(.scenario) func theAppStartsAndKeepsItsAccounts() async throws {
        let world = try await MailWorld.make(starts: false, prepare: { _ in })
        defer { world.close() }
        let app = world.app

        try await step("before the engine answers nothing is opened and a call waits to be sent when it does") {
            app.appeared()
            #expect(!app.isAddingAccount)
            let sent = Task { @MainActor in
                await app.onEngineResult { client throws(ClientError) in try await client.networkChanged() }
            }
            #expect(await world.commands("sync.network_changed").isEmpty)
            await app.startEngine()
            guard case .success = try await finished(sent).get() else {
                Issue.record("the call was refused")
                return
            }
            #expect(await world.commands("sync.network_changed").count == 1)
        }
        try await step("with no account the first one is added from a screen that cannot be left, and a read that fails is not no account") {
            #expect(app.isAddingAccount && app.addingFirstAccount)
            app.isAddingAccount = false
            await world.mail.addAccount("anna@example.org")
            await app.reloadEngineAccounts()
            app.isAddingAccount = true
            #expect(!app.addingFirstAccount)
            app.isAddingAccount = false
            let unreadable = try await MailWorld.make { mail in await mail.fail("accounts.list") }
            defer { unreadable.close() }
            unreadable.app.appeared()
            #expect(!unreadable.app.isAddingAccount)
        }
        try await step("an added or restored account shows with its folders at once and is brought in step") {
            let added = await world.mail.addAccount("bo@example.org")
            let account = try #require(await app.client.accounts().first { $0.id == added })
            await app.setup.accountAdded(account)
            #expect(app.engineAccounts.map(\.id).contains(added))
            #expect(app.engineFolders.contains { $0.account == added && $0.kind == .inbox })
            #expect(await world.commands("sync.refresh").last?.params == ["area": "all"])
            await world.mail.addAccount("cy@example.org")
            await app.setup.restoredFromSetup()
            #expect(app.engineAccounts.map(\.address) == ["anna@example.org", "bo@example.org", "cy@example.org"])
            #expect(Set(app.engineFolders.map(\.account)).count == 3)
        }
        try await step("an account is in its first sync until a sync ends, and one the engine has synced never is") {
            let id = try #require(app.engineAccounts.first?.id)
            #expect(!app.isFirstSync(id) && !app.isFirstSync("no-such-account"))
            let fresh = await world.mail.addAccount("dee@example.org")
            await world.mail.changeAccounts { $0.change(fresh) { $0.state = nil } }
            await app.reloadEngineAccounts()
            #expect(app.isFirstSync(fresh))
            func sync(_ state: String) async {
                await world.engine.broadcast("sync", .object(["account": .string(fresh), "state": .string(state), "pending": .number(0)]))
            }
            await sync("syncing")
            try await waitUntil("syncing") { app.engineAccounts.first { $0.id == fresh }?.sync.state == .syncing }
            #expect(app.isFirstSync(fresh))
            await sync("synced")
            try await waitUntil("the first sync ended") { !app.isFirstSync(fresh) }
            await sync("syncing")
            try await waitUntil("syncing") { app.engineAccounts.first { $0.id == fresh }?.sync.state == .syncing }
            #expect(!app.isFirstSync(fresh), "a later sync is no first one")
        }
        try await step("the sync button does not wait, a pull syncs what the list shows, and a failed one is told") {
            await app.syncNow()
            #expect(await world.commands("sync.refresh").last?.params == ["area": "all", "wait": "no"])
            await app.pullRefresh()
            let barrier = Task { @MainActor in
                await app.onEngineResult { client throws(ClientError) in try await client.networkChanged() }
            }
            _ = await barrier.value
            #expect(await world.commands("sync.refresh").last?.params["area"] == "shown")
            await world.mail.fail("sync.refresh")
            await app.pullRefresh()
            #expect(app.refreshFailed)
            await world.mail.succeed("sync.refresh")
            await app.syncNow()
            #expect(!app.refreshFailed)
            await world.mail.fail("sync.refresh")
            await app.syncNow()
            #expect(app.refreshFailed)
            await world.mail.succeed("sync.refresh")
        }
        try await step("an answer that is older than a broadcast never overwrites what the broadcast said") {
            let anna = try #require(app.engineAccounts.first { $0.address == "anna@example.org" }?.id)
            let inbox = await world.mail.folder(anna, .inbox)
            @MainActor func unread() -> Int? { app.engineFolders.first { $0.id == inbox }?.unread }
            await world.mail.hold("mail.folders")
            let folders = Task { await app.reloadEngineFolders() }
            try await world.mail.whenHeld("mail.folders")
            await world.broadcast(MailBroadcast(account: anna, folder: inbox, added: ["m9"], threads: ["t9"], unread: 1))
            try await waitUntil("the unread count") { unread() == 1 }
            await world.mail.release("mail.folders")
            await folders.value
            #expect(unread() == 1)

            await world.mail.hold("accounts.list")
            let accounts = Task { await app.reloadEngineAccounts() }
            try await world.mail.whenHeld("accounts.list")
            await world.engine.broadcast("sync", .object(["account": .string(anna), "state": .string("syncing"), "pending": .number(0)]))
            try await waitUntil("syncing") { app.engineAccounts.first { $0.id == anna }?.sync.state == .syncing }
            await world.mail.release("accounts.list")
            await accounts.value
            #expect(app.engineAccounts.first { $0.id == anna }?.sync.state == .syncing)
        }
        try await step("the calendars' read moves whenever the engine answers again or the accounts change") {
            var seen = [app.calendarReads]
            @MainActor func moved() -> Bool {
                let now = app.calendarReads
                defer { seen.append(now) }
                return !seen.contains(now)
            }
            #expect(app.calendarReads.ready)
            await app.sceneChanged(toActive: false, grace: .milliseconds(10)).value
            await app.sceneChanged(toActive: true).value
            #expect(moved())
            await world.engine.broadcast("calendar", .object(["account": .string(app.engineAccounts[0].id)]))
            try await waitUntil("the calendar broadcast") { !seen.contains(app.calendarReads) }
            #expect(moved())
            await world.mail.addAccount("eve@example.org")
            await app.reloadEngineAccounts()
            #expect(moved())
        }
    }

    @Test(.scenario) func theAppInTheBackgroundAndBack() async throws {
        let world = try await MailWorld.make { mail in
            await mail.addAccount("anna@example.org")
        }
        defer { world.close() }
        let app = world.app

        try await step("a network change reaches the engine only in the front, and a metered connection told meanwhile on the return") {
            await app.networkChanged().value
            #expect(await world.commands("sync.network_changed").count == 1)
            await app.networkPath(expensive: false, constrained: false).value
            #expect(await world.commands("sync.metered").map(\.params) == [["metered": "no"]])
            app.sceneChanged(toActive: false, grace: .milliseconds(10))
            await app.networkChanged().value
            await app.networkPath(expensive: true, constrained: false).value
            #expect(await world.commands("sync.network_changed").count == 1)
            #expect(await world.commands("sync.metered").count == 1)
            await app.sceneChanged(toActive: true).value
            await app.networkChanged().value
            #expect(await world.commands("sync.network_changed").count == 2)
            #expect(await world.commands("sync.metered").map(\.params) == [["metered": "no"], ["metered": "yes"]])
        }
        try await step("a call made while suspended is answered on the return and mail told meanwhile shows then, with no failure") {
            let anna = try #require(app.engineAccounts.first?.id)
            let inbox = await world.mail.folder(anna, .inbox)
            await world.mail.add(anna, subject: "One")
            let model = InboxModel(app: app, scope: .allAccounts, defaults: freshDefaults())
            await model.settled()
            await app.sceneChanged(toActive: false, grace: .milliseconds(10)).value
            let call = Task { @MainActor in
                await app.onEngineResult { client throws(ClientError) in try await client.networkChanged() }
            }
            try await world.until("the call held by the engine") { await world.engine.heldCommands == 1 }
            let added = await world.mail.add(anna, subject: "Two", thread: "t-two")
            await world.broadcast(MailBroadcast(account: anna, folder: inbox, added: [added], threads: ["t-two"], unread: 917))
            try await waitUntil("the broadcast taken") { app.engineFolders.first { $0.id == inbox }?.unread == 917 }
            #expect(!model.failed)
            await app.sceneChanged(toActive: true).value
            guard case .success = try await finished(call).get() else {
                Issue.record("the call did not succeed")
                return
            }
            try await waitUntil("the mail shows") { model.sections.flatMap(\.rows).contains { $0.id == added } }
            await model.settled()
            #expect(!model.failed)
        }
        try await step("two quick trips lose no command, and the engine ends up resumed") {
            func zone(_ id: String) async {
                await app.onEngine { client throws(ClientError) in try await client.zoneChanged(id) }
            }
            app.sceneChanged(toActive: false, grace: .milliseconds(10))
            await zone("Europe/Oslo")
            app.sceneChanged(toActive: true)
            await zone("Europe/Rome")
            app.sceneChanged(toActive: false, grace: .milliseconds(10))
            await zone("Europe/Paris")
            await app.sceneChanged(toActive: true).value
            let zones = await world.commands("sync.zone_changed").compactMap { $0.params["zone"] }
            for expected in ["Europe/Oslo", "Europe/Rome", "Europe/Paris"] {
                #expect(zones.filter { $0 == expected }.count == 1, "\(expected) in \(zones)")
            }
            #expect(await !world.engine.suspended && !app.engineSuspended)
        }
    }

    @Test(.scenario) func theHostSuspendsAndResumesTheEngine() async throws {
        try await step("a quick trip resumes the engine, the grace left is what the trip did not use, and a held file is told") {
            let mail = FakeMailEngine()
            await mail.addAccount("anna@example.org")
            let engine = ScriptedEngine(mail.script)
            let clock = HandClock()
            let host = FakeEngineHost(engine: engine, resuming: { await clock.advance(by: .milliseconds(300)) })
            let app = AppModel(client: AppModel.engineClient(engine), host: host)
            app.graceClock = { clock.now }
            await app.startEngine()
            await app.sceneChanged(toActive: false, grace: .milliseconds(10)).value
            await app.sceneChanged(toActive: true).value
            #expect(await host.calls == ["suspend", "resume"] && app.engineStatus == .ready)
            await app.sceneChanged(toActive: false, grace: .milliseconds(10)).value
            app.sceneChanged(toActive: true)
            await app.sceneChanged(toActive: false, grace: .milliseconds(500)).value
            let given = await host.suspends
            #expect(given.count == 3 && given.last == .milliseconds(200), "given \(given)")
            await app.sceneChanged(toActive: true).value

            let held = AppModel(client: AppModel.engineClient(ScriptedEngine()), host: FakeEngineHost(suspendFails: true))
            await held.startEngine()
            await held.sceneChanged(toActive: false, grace: .milliseconds(10)).value
            #expect(held.engineHeldFiles)
            let clean = AppModel(client: AppModel.engineClient(ScriptedEngine()), host: FakeEngineHost())
            await clean.startEngine()
            await clean.sceneChanged(toActive: false, grace: .milliseconds(10)).value
            #expect(!clean.engineHeldFiles)
        }
        try await step("a return is not queued behind the trip to the background, and what is asked while suspended waits for the return") {
            let mail = FakeMailEngine()
            await mail.addAccount("anna@example.org")
            let engine = ScriptedEngine(mail.script)
            let gate = TestGate()
            defer { gate.open() }
            let host = FakeEngineHost(engine: engine, suspendGate: gate)
            let app = AppModel(client: AppModel.engineClient(engine), host: host)
            await app.startEngine()
            let trip = app.sceneChanged(toActive: false, grace: .milliseconds(10))
            try await waitUntilAsync("the suspension held") { gate.arrived == 1 }
            app.sceneChanged(toActive: true)
            try await waitUntilAsync("the resume while the suspension is held") { await host.resumes == 1 }
            #expect(!gate.isOpen)
            gate.open()
            // The held suspension reaches this engine after its return: it is let go here.
            await trip.value
            await engine.resume()

            let clock = HandClock()
            let other = FakeMailEngine()
            await other.addAccount("anna@example.org")
            let scripted = ScriptedEngine(other.script)
            let background = FakeEngineHost(engine: scripted)
            let model = AppModel(client: AppModel.engineClient(scripted), host: background)
            model.graceClock = { clock.now }
            await model.startEngine()
            let suspending = model.sceneChanged(toActive: false, grace: .seconds(7))
            clock.advance(by: .seconds(1))
            await suspending.value
            #expect(await background.suspends == [.seconds(6)])
            let refreshing = Task { @MainActor in await model.refresh() }
            let changing = Task { @MainActor in await model.dayChanged() }
            try await waitUntilAsync("a call held by the engine") { await scripted.heldCommands > 0 }
            await model.sceneChanged(toActive: true).value
            try await finished(refreshing).get()
            try await finished(changing).get()
            #expect(await scripted.commands.contains { $0.command == "sync.day_changed" })
        }
    }

    @Test(.scenario) func theStartAndTheEnginesComingAndGoing() async throws {
        try await step("accounts load from the engine and a sync broadcast moves their state without asking for the list again") {
            let engine = engine([account(work, "Work"), account(home, "Home", state: "offline")])
            let app = app(engine)
            await app.startEngine()
            #expect(app.engineStatus == .ready && app.engineAccounts.map(\.name) == ["Work", "Home"])
            #expect(app.engineAccounts.last?.sync.state == .offline)
            #expect(await engine.commands.contains { $0.command == "sync.zone_changed" })
            await app.settleAttention()
            let listed = await engine.commands.filter { $0.command == "accounts.list" }.count
            let moved = JSONValue.object(["account": .string(home), "state": .string("synced"), "pending": .number(2)])
            await engine.broadcast("sync", moved)
            try await waitUntil("the sync moved") { app.engineAccounts.last?.sync == AccountSync(state: .synced, pending: 2) }
            #expect(await engine.commands.filter { $0.command == "accounts.list" }.count == listed)
        }
        try await step("the engine is told a metered connection at its start and at each change, and no path says nothing") {
            let engine = engine([])
            let quiet = app(engine)
            await quiet.startEngine()
            #expect(await engine.commands.filter { $0.command == "sync.metered" }.isEmpty)
            let metered = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["accounts": .array([])]))] }
            let model = app(metered)
            let told = { await metered.commands.filter { $0.command == "sync.metered" }.map { $0.params["metered"] ?? "" } }
            model.networkPath(expensive: true, constrained: false)
            #expect(await told().isEmpty)
            await model.startEngine()
            #expect(await told() == ["yes"])
            await model.networkPath(expensive: false, constrained: true).value
            #expect(await told() == ["yes"])
            await model.networkPath(expensive: false, constrained: false).value
            await model.networkPath(expensive: false, constrained: false).value
            await model.networkPath(expensive: true, constrained: true).value
            #expect(await told() == ["yes", "no", "yes"])
        }
        try await step("the lists read while every other start step is held, and the account details are asked for together") {
            let steps = ["setup.import", "sync.zone_changed", "accounts.list", "accounts.get", "mail.folders", "push.token", "push.import_registry"]
            let mail = FakeMailEngine()
            await mail.addAccount("anna@example.org")
            let engine = ScriptedEngine(mail.script)
            for held in steps { engine.hold(held, times: 10) }
            let model = AppModel(client: AppModel.engineClient(engine), host: FakeEngineHost(engine: engine))
            let lists = ListWatch()
            model.listenToMail(lists)
            let start = Task { @MainActor in await model.startEngine() }
            defer { for held in steps { engine.release(held) } }
            try await waitUntil("the lists told the engine answers") { lists.answered > 0 }
            for held in steps { engine.release(held) }
            try await finished(start).get()

            let details = FakeMailEngine()
            let first = await details.addAccount("anna@example.org")
            let second = await details.addAccount("bo@example.org")
            let scripted = ScriptedEngine(details.script)
            scripted.hold("accounts.get", times: 1) { $0.params["id"] == first }
            let other = AppModel(client: AppModel.engineClient(scripted), host: FakeEngineHost(engine: scripted))
            let starting = Task { @MainActor in await other.startEngine() }
            defer { scripted.release("accounts.get") }
            try await scripted.whenHeld("accounts.get")
            try await waitUntilAsync("the second account's settings asked for") {
                await scripted.commands.contains { $0.command == "accounts.get" && $0.params["id"] == second }
            }
            scripted.release("accounts.get")
            try await finished(starting).get()
        }
        try await step("the start does not wait for push's renewal or its token, nor the calendar for the zone") {
            let gate = TestGate()
            defer { gate.open() }
            let held = ScriptedEngine { request, _ in
                switch request.command {
                case "push.renew":
                    await gate.wait()
                    return [ScriptedEngine.result(.object(["deferred": .bool(false)]))]
                case "accounts.list": return [ScriptedEngine.result(.object(["accounts": .array([account(work, "Work")])]))]
                default: return [ScriptedEngine.result(.object([:]))]
                }
            }
            let model = app(held)
            model.push.token = Data("apns-token".utf8)
            let started = Task { await model.startEngine() }
            try await waitUntilAsync("the renewal asked for") { await held.commands.contains { $0.command == "push.renew" } }
            try await finished(started, "the start, the renewal held").get()
            #expect(model.engineAccounts.map(\.id) == [work])
            let arrived = Task { await model.push.pushTokenArrived(Data("apns-token".utf8)) }
            try await waitUntil("the token's renewal asked for") { model.push.renewalsAsked == 2 }
            gate.open()
            try await finished(arrived).get()
            #expect(await held.commands.filter { $0.command == "push.renew" }.count == 1)
            #expect(!model.push.isPushRenewalDue())

            let zone = engine([account(work, "Work")])
            zone.hold("sync.zone_changed")
            defer { zone.release("sync.zone_changed") }
            let calendar = app(zone)
            let starting = Task { await calendar.startEngine() }
            try await zone.whenHeld("sync.zone_changed")
            #expect(!calendar.calendarReads.ready)
            zone.release("sync.zone_changed")
            try await waitUntil("the calendar reads once the zone is told") { calendar.calendarReads.ready }
            try await finished(starting).get()
        }
        try await step("a renewal that is deferred leaves push due, one naming a retry is due again then, and renewals never run beside each other") {
            let now = Date(timeIntervalSince1970: 1_797_069_600)
            let deferred = app(renewing(deferred: true))
            await deferred.startEngine()
            await deferred.push.renewPushIfDue(now: now)
            #expect(deferred.push.isPushRenewalDue(now: now.addingTimeInterval(60)))
            let retry = app(renewing(deferred: false, retryAt: "2026-12-12T10:15:00Z"))
            await retry.startEngine()
            await retry.push.renewPushIfDue(now: now)
            #expect(!retry.push.isPushRenewalDue(now: now.addingTimeInterval(60)))
            #expect(retry.push.isPushRenewalDue(now: now.addingTimeInterval(15 * 60)))

            let gate = TestGate()
            defer { gate.open() }
            let running = Mutex((now: 0, most: 0))
            let held = ScriptedEngine { request, _ in
                switch request.command {
                case "push.renew":
                    running.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
                    await gate.wait()
                    running.withLock { $0.now -= 1 }
                    return [ScriptedEngine.result(.object(["deferred": .bool(false)]))]
                case "accounts.list": return [ScriptedEngine.result(.object(["accounts": .array([])]))]
                default: return [ScriptedEngine.result(.object([:]))]
                }
            }
            let model = app(held)
            await model.startEngine()
            let first = Task { await model.push.renewPushForAccountsBroughtHere() }
            try await waitUntilAsync("the first renewal asked for") { await held.commands.contains { $0.command == "push.renew" } }
            let due = Task { await model.push.renewPushIfDue() }
            let brought = Task { await model.push.renewPushForAccountsBroughtHere() }
            try await waitUntil("every renewal asked for") { model.push.renewalsAsked == 3 }
            gate.open()
            for task in [first, due, brought] { try await finished(task, "a renewal").get() }
            #expect(running.withLock { $0.most } == 1)
            #expect(await held.commands.filter { $0.command == "push.renew" }.count == 2)
        }
        try await step("an engine that goes shows as gone, a call on it is answered at once, and the next start reaches the engine again") {
            let gate = TestGate()
            defer { gate.open() }
            let first = ScriptedEngine { request, _ in
                if request.command == "accounts.list" { await gate.wait() }
                return [ScriptedEngine.result(.object(["accounts": .array([]), "zone": .string("UTC")]))]
            }
            let host = FakeEngineHost(connections: [engine([account(work, "Work")])])
            let model = app(first, host: host)
            let started = Task { await model.startEngine() }
            try await waitUntilAsync("the start's accounts.list held") { await first.commands.contains { $0.command == "accounts.list" } }
            await first.close()
            try await finished(started).get()
            #expect(model.engineStatus == .gone)
            gate.open()
            let answered = Task { @MainActor in
                let answer: Int? = await model.onEngine { _ throws(ClientError) in 1 }
                return answer
            }
            #expect(try await finished(answered).get() == nil)
            await model.sceneChanged(toActive: true).value
            #expect(await host.connectionsGiven == 1 && model.engineStatus == .ready)
            #expect(model.engineAccounts.map(\.id) == [work])
        }
        try await step("an engine started again is renewed on its own") {
            let gate = TestGate()
            defer { gate.open() }
            let first = ScriptedEngine { request, _ in
                if request.command == "push.renew" { await gate.wait() }
                return [ScriptedEngine.result(.object(["accounts": .array([])]))]
            }
            let second = renewing(deferred: false)
            let model = app(first, host: FakeEngineHost(connections: [second]))
            model.push.token = Data("apns-token".utf8)
            await model.startEngine()
            try await waitUntilAsync("the first engine's renewal asked for") { await first.commands.contains { $0.command == "push.renew" } }
            await first.close()
            try await waitUntil("the first engine gone") { model.engineStatus == .gone }
            await model.sceneChanged(toActive: true).value
            try await waitUntil("the second engine renewed") { !model.push.isPushRenewalDue() }
            #expect(await second.commands.filter { $0.command == "push.renew" }.count == 1)
        }
    }
}
