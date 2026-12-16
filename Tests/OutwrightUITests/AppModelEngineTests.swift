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

/// An engine with these accounts; every other command answers an empty result.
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

/// Holds a command (or any work) until the test lets it go.
actor CommandGate {
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if open { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        open = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

@MainActor
private func newApp(_ engine: ScriptedEngine, host: FakeEngineHost = FakeEngineHost()) throws -> AppModel {
    AppModel(client: AppModel.engineClient(engine), host: host)
}

/// An engine whose `push.renew` answers `deferred`, and `retryAt` when given.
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

@MainActor @Suite struct AppModelEngineTests {
    /// A renewal the engine could not finish (no token from APNs yet) leaves push due, so the next
    /// time the app comes to the front asks again instead of waiting twelve hours.
    @Test func aDeferredPushRenewalLeavesItDue() async throws {
        let now = Date()
        let deferred = try newApp(renewing(deferred: true))
        await deferred.startEngine()
        await deferred.push.renewPushIfDue(now: now)
        #expect(deferred.push.isPushRenewalDue(now: now.addingTimeInterval(60)))
        let finished = try newApp(renewing(deferred: false))
        await finished.startEngine()
        await finished.push.renewPushIfDue(now: now)
        #expect(!finished.push.isPushRenewalDue(now: now.addingTimeInterval(60)))
    }

    /// Accounts a setup brought here renew push at once, though it was just renewed.
    @Test func accountsBroughtHereRenewPushAtOnce() async throws {
        let now = Date()
        let engine = renewing(deferred: false)
        let app = try newApp(engine)
        await app.startEngine()
        await app.push.renewPushIfDue(now: now)
        #expect(!app.push.isPushRenewalDue(now: now.addingTimeInterval(60)))
        await app.push.renewPushForAccountsBroughtHere()
        #expect(await engine.commands.filter { $0.command == "push.renew" }.count == 2)
    }

    /// Accounts brought here before APNs's token came (their renewal deferred) renew push again when
    /// it comes, though push was renewed earlier this launch.
    @Test func accountsBroughtHereBeforeTheTokenRenewPushWhenItComes() async throws {
        let renewals = Mutex(0)
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "push.renew":
                // The first finishes (no account yet), the next waits for the token.
                let count = renewals.withLock { $0 += 1; return $0 }
                return [ScriptedEngine.result(.object(["deferred": .bool(count == 2)]))]
            case "accounts.list": return [ScriptedEngine.result(.object(["accounts": .array([])]))]
            default: return [ScriptedEngine.result(.object([:]))]
            }
        }
        let app = try newApp(engine)
        await app.startEngine()
        await app.push.renewPushIfDue()
        await app.push.renewPushForAccountsBroughtHere()
        await app.push.pushTokenArrived(Data("apns-token".utf8))
        #expect(renewals.withLock { $0 } == 3)
    }

    /// A renewal that names when an account waiting after a failure may be tried again is due again
    /// from then, not twelve hours later.
    @Test func aRenewalNamingARetryIsDueAgainThen() async throws {
        let now = Date(timeIntervalSince1970: 1_797_069_600)
        let app = try newApp(renewing(deferred: false, retryAt: "2026-12-12T10:15:00Z"))
        await app.startEngine()
        await app.push.renewPushIfDue(now: now)
        #expect(!app.push.isPushRenewalDue(now: now.addingTimeInterval(60)))
        #expect(app.push.isPushRenewalDue(now: now.addingTimeInterval(15 * 60)))
    }

    /// The engine is told whether the connection is metered (expensive or constrained) at its
    /// start and at every change, never again for a path that leaves it as it was.
    @Test func theEngineIsToldAMeteredConnectionAtItsStartAndAtEachChange() async throws {
        let engine = engine([])
        let app = try newApp(engine)
        let told = { await engine.commands.filter { $0.command == "sync.metered" }.map { $0.params["metered"] ?? "" } }
        app.networkPath(expensive: true, constrained: false)
        #expect(await told().isEmpty)
        await app.startEngine()
        #expect(await told() == ["yes"])
        await app.networkPath(expensive: false, constrained: true).value
        #expect(await told() == ["yes"])
        await app.networkPath(expensive: false, constrained: false).value
        #expect(await told() == ["yes", "no"])
        await app.networkPath(expensive: false, constrained: false).value
        #expect(await told() == ["yes", "no"])
        await app.networkPath(expensive: true, constrained: true).value
        #expect(await told() == ["yes", "no", "yes"])
    }

    /// Before the system said anything of the path, the engine is told nothing of it.
    @Test func noPathSaysNothingOfAMeteredConnection() async throws {
        let engine = engine([])
        let app = try newApp(engine)
        await app.startEngine()
        #expect(await engine.commands.filter { $0.command == "sync.metered" }.isEmpty)
    }

    @Test func testAccountsLoadFromEngine() async throws {
        let engine = engine([account(work, "Work"), account(home, "Home", state: "offline")])
        let app = try newApp(engine)
        await app.startEngine()
        #expect(app.engineStatus == .ready)
        #expect(app.engineAccounts.map(\.name) == ["Work", "Home"])
        #expect(app.engineAccounts.last?.sync.state == .offline)
        // The engine is told the phone's zone at its start: it cannot read it where it runs.
        #expect(await engine.commands.contains { $0.command == "sync.zone_changed" })

        // A sync broadcast moves the account's state without asking for the list again. The start's
        // look at attention reads the list too, without the start waiting for it: it is let end first.
        await app.settleAttention()
        let listed = await engine.commands.filter { $0.command == "accounts.list" }.count
        let moved = JSONValue.object(["account": .string(home), "state": .string("synced"), "pending": .number(2)])
        await engine.broadcast("sync", moved)
        try await waitUntil { app.engineAccounts.last?.sync == AccountSync(state: .synced, pending: 2) }
        #expect(app.engineAccounts.last?.sync == AccountSync(state: .synced, pending: 2))
        #expect(await engine.commands.filter { $0.command == "accounts.list" }.count == listed)
    }

    @Test func testForegroundResumesEngine() async throws {
        let host = FakeEngineHost()
        let app = try newApp(engine([]), host: host)
        await app.startEngine()
        await app.sceneChanged(toActive: false, grace: .seconds(5)).value
        await app.sceneChanged(toActive: true).value
        #expect(await host.resumes == 1)
        #expect(app.engineStatus == .ready)
    }

    @Test func testBackgroundSuspendsWithinGrace() async throws {
        let host = FakeEngineHost()
        let engine = engine([account(work, "Work")])
        let app = try newApp(engine, host: host)
        // The grace is counted on a clock only the test moves: the moment before the suspension
        // is the one the test says, however busy the machine.
        let clock = HandClock()
        app.graceClock = { clock.now }
        await app.startEngine()
        let suspending = app.sceneChanged(toActive: false, grace: .seconds(7))
        clock.advance(by: .seconds(1))
        await suspending.value
        // What is left of the grace: all of it but the moment before the suspension.
        let given = await host.suspends
        #expect(given == [.seconds(6)])
        // Suspended, nothing is asked of the engine: it would wait for the return to the front.
        let asked = await engine.commands.count
        await app.refresh()
        await app.dayChanged()
        #expect(await engine.commands.count == asked)
    }

    /// The engine's start reads the accounts and lists without waiting for push's renewal, which
    /// brings every account in step and may take long (#302); the renewal ends on its own, once.
    @Test func theStartDoesNotWaitForPushsRenewal() async throws {
        let gate = CommandGate()
        defer { Task { await gate.release() } }
        let held = ScriptedEngine { request, _ in
            switch request.command {
            case "push.renew":
                await gate.wait()
                return [ScriptedEngine.result(.object(["deferred": .bool(false)]))]
            case "accounts.list": return [ScriptedEngine.result(.object(["accounts": .array([account(work, "Work")])]))]
            default: return [ScriptedEngine.result(.object([:]))]
            }
        }
        let app = try newApp(held)
        app.push.token = Data("apns-token".utf8)
        let started = Task { await app.startEngine() }
        try await waitUntilAsync("the renewal asked for") { await held.commands.contains { $0.command == "push.renew" } }
        _ = try await finished(started, "the start, the renewal held")
        #expect(app.engineAccounts.map(\.id) == [work])
        // APNs's token arriving meanwhile joins the renewal under way instead of asking another.
        let arrived = Task { await app.push.pushTokenArrived(Data("apns-token".utf8)) }
        try await waitUntilAsync("the token handed again") {
            await held.commands.filter { $0.command == "push.token" }.count == 2
        }
        try await waitUntil("the token's renewal asked for") { app.push.renewalsAsked == 2 }
        await gate.release()
        _ = try await finished(arrived, "the token's arrival, the renewal done")
        #expect(await held.commands.filter { $0.command == "push.renew" }.count == 1)
        #expect(!app.push.isPushRenewalDue())
    }

    /// Renewals asked for while one runs never run beside it: one due joins it, and those that
    /// must follow a change (push included, accounts brought here) share one renewal after it.
    @Test func renewalsNeverRunBesideEachOther() async throws {
        let gate = CommandGate()
        defer { Task { await gate.release() } }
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
        let app = try newApp(held)
        await app.startEngine()
        let first = Task { await app.push.renewPushForAccountsBroughtHere() }
        try await waitUntilAsync("the first renewal asked for") { await held.commands.contains { $0.command == "push.renew" } }
        let due = Task { await app.push.renewPushIfDue() }
        let brought = Task { await app.push.renewPushForAccountsBroughtHere() }
        let broughtToo = Task { await app.push.renewPushForAccountsBroughtHere() }
        try await waitUntil("every renewal asked for") { app.push.renewalsAsked == 4 }
        await gate.release()
        for task in [first, due, brought, broughtToo] { _ = try await finished(task, "a renewal") }
        #expect(running.withLock { $0.most } == 1)
        #expect(await held.commands.filter { $0.command == "push.renew" }.count == 2)
    }

    /// An engine started again while the last one's renewal still ran is renewed on its own.
    @Test func anEngineStartedAgainIsRenewedOnItsOwn() async throws {
        let gate = CommandGate()
        defer { Task { await gate.release() } }
        let first = ScriptedEngine { request, _ in
            if request.command == "push.renew" { await gate.wait() }
            return [ScriptedEngine.result(.object(["accounts": .array([])]))]
        }
        let second = renewing(deferred: false)
        let app = try newApp(first, host: FakeEngineHost(connections: [second]))
        app.push.token = Data("apns-token".utf8)
        await app.startEngine()
        try await waitUntilAsync("the first engine's renewal asked for") {
            await first.commands.contains { $0.command == "push.renew" }
        }
        await first.close()
        try await waitUntil("the first engine gone") { app.engineStatus == .gone }
        await app.sceneChanged(toActive: true).value
        try await waitUntil("the second engine renewed") { !app.push.isPushRenewalDue() }
        #expect(await second.commands.filter { $0.command == "push.renew" }.count == 1)
    }

    @Test func testEngineGoneShowsError() async throws {
        let gate = CommandGate()
        let first = ScriptedEngine { request, _ in
            if request.command == "accounts.list" { await gate.wait() }
            return [ScriptedEngine.result(.object(["accounts": .array([]), "zone": .string("UTC")]))]
        }
        let second = engine([account(work, "Work")])
        let host = FakeEngineHost(connections: [second])
        let app = try newApp(first, host: host)
        let started = Task { await app.startEngine() }
        try await waitUntilAsync("the start's accounts.list held at the gate") {
            await first.commands.contains { $0.command == "accounts.list" }
        }

        // The pipe closes under a call: the call ends, and the screen says the engine is gone.
        await first.close()
        await started.value
        #expect(app.engineStatus == .gone)
        await gate.release()

        // The next start reaches the engine again.
        await app.sceneChanged(toActive: true).value
        #expect(await host.connectionsGiven == 1)
        #expect(app.engineStatus == .ready)
        #expect(app.engineAccounts.map(\.id) == [work])
    }

    /// The engine's start reads the accounts without waiting for the push token to be taken, which
    /// waits for a renewal under way on the engine and may call the relay (#305).
    @Test func theStartDoesNotWaitForThePushToken() async throws {
        let gate = CommandGate()
        defer { Task { await gate.release() } }
        let held = ScriptedEngine { request, _ in
            switch request.command {
            case "push.token": await gate.wait()
            case "accounts.list": return [ScriptedEngine.result(.object(["accounts": .array([account(work, "Work")])]))]
            default: break
            }
            return [ScriptedEngine.result(.object([:]))]
        }
        let app = try newApp(held)
        app.push.token = Data("apns-token".utf8)
        let started = Task { await app.startEngine() }
        try await waitUntilAsync("the token handed") { await held.commands.contains { $0.command == "push.token" } }
        _ = try await finished(started, "the start, the token held")
        #expect(app.engineAccounts.map(\.id) == [work])
        // Taken at last, the token's renewal follows it.
        await gate.release()
        try await waitUntilAsync("the token's renewal") { await held.commands.contains { $0.command == "push.renew" } }
    }

    /// The engine's start reads the accounts and lets the lists list before it tells the engine
    /// what they do not depend on (the bell, the signature), each a round trip of its own (#311).
    @Test func theStartReadsTheAccountsBeforeTellingTheRest() async throws {
        let gate = CommandGate()
        defer { Task { await gate.release() } }
        let held = engine([account(work, "Work")])
        // Every settings request (the bell's, the signature's) waits at the gate.
        await held.setSettingsScript { _ in
            await gate.wait()
            return .null
        }
        let app = try newApp(held)
        let started = Task { await app.startEngine() }
        try await waitUntil("the accounts read and the lists listing, the settings held") {
            app.engineAccounts.map(\.id) == [work] && app.engineAnswers > 0
        }
        await gate.release()
        _ = try await finished(started, "the start")
    }

    /// The engine lays the events out in the phone's zone, which it keeps only while it runs: the
    /// calendar reads nothing until the start has told it, so no event shows at a wrong time (#311).
    @Test func theCalendarReadsOnlyOnceTheEngineKnowsTheZone() async throws {
        let held = engine([account(work, "Work")])
        held.hold("sync.zone_changed")
        defer { held.release("sync.zone_changed") }
        let app = try newApp(held)
        let started = Task { await app.startEngine() }
        try await held.whenHeld("sync.zone_changed")
        #expect(!app.calendarReads.ready, "the calendar waits for the zone")
        held.release("sync.zone_changed")
        try await waitUntil("the calendar reads once the zone is told") { app.calendarReads.ready }
        _ = try await finished(started, "the start")
    }

    /// At launch the badge is counted once the engine has started, never after push's work, which
    /// may wait long on a renewal (#306).
    @Test func theLaunchCountsTheBadgeWithoutWaitingForPush() async throws {
        let gate = CommandGate()
        defer { Task { await gate.release() } }
        let held = ScriptedEngine { request, _ in
            switch request.command {
            case "push.renew": await gate.wait()
            case "push.included": return [ScriptedEngine.result(.object(["included": .bool(true)]))]
            case "accounts.list": return [ScriptedEngine.result(.object(["accounts": .array([])]))]
            default: break
            }
            return [ScriptedEngine.result(.object([:]))]
        }
        let app = try newApp(held)
        app.push.support = PushSupport(askPermission: { false }, registerForRemote: {})
        app.setBadge = { _ in }
        let launched = Task { await app.launchOnEngine(token: { nil }, defaults: freshDefaults()) }
        try await waitUntilAsync("push renewed after it is told included") {
            await held.commands.contains { $0.command == "push.renew" }
        }
        try await waitUntilAsync("the badge counted, the renewal held") {
            await held.commands.contains { $0.command == "mail.unread_count" }
        }
        await gate.release()
        _ = try await finished(launched, "the launch")
    }
}
