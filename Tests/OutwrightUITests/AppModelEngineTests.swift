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
}
