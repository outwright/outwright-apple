// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightUI
import Synchronization
import Testing

@testable import OutwrightPhone

/// What happened, in order, across the app's engine and the one-shot engine.
final class Steps: Sendable {
    let taken = Mutex<[String]>([])
    let suspensions = Mutex<[Duration]>([])
    let deadlines = Mutex<[Date]>([])
    let posted = Mutex<[PlannedNotice]>([])

    func note(_ step: String) { taken.withLock { $0.append(step) } }
    var all: [String] { taken.withLock { $0 } }
}

/// The app's own engine host, recording its suspensions.
actor StepHost: EngineHosting {
    let steps: Steps

    init(steps: Steps) {
        self.steps = steps
    }

    func connection() throws(EngineHostFailure) -> any EngineConnection {
        throw EngineHostFailure(reason: "not started in these tests")
    }

    func suspend(grace: Duration) async throws(EngineHostFailure) {
        steps.note("suspend")
        steps.suspensions.withLock { $0.append(grace) }
    }

    func resume() async throws(EngineHostFailure) {
        steps.note("resume")
    }
}

/// A one-shot engine with one account, `a1`, and `notices` of new mail for it.
func oneShotEngine(notices: Int) -> ScriptedEngine {
    ScriptedEngine { request, _ in
        switch request.command {
        case "accounts.list":
            let account: JSONValue = .object([
                "id": .string("a1"), "name": .string("Work"), "address": .string("a1@example.org"),
                "provider": .string("imap"), "sync": .object(["pending": .number(0), "state": .string("synced")])
            ])
            return [ScriptedEngine.result(.object(["accounts": .array([account])]))]
        case "push.status":
            let row: JSONValue = .object(["account": .string("a1"), "enabled": .bool(false)])
            return [ScriptedEngine.result(.object(["offered": .bool(true), "accounts": .array([row])]))]
        case "mail.new_notices":
            let waiting = (0 ..< notices).map { number in
                JSONValue.object([
                    "account": .string("a1"), "message": .string("m\(number + 1)"),
                    "from": .object(["name": .string("Bo"), "email": .string("bo@example.org")]),
                    "subject": .string("Subject \(number)"), "protected": .bool(false), "focused": .bool(true)
                ])
            }
            return [ScriptedEngine.result(.object(["notices": .array(waiting)]))]
        default:
            return [ScriptedEngine.result(.object([:]))]
        }
    }
}

@MainActor
@Suite struct PhoneBackgroundTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func background(
        steps: Steps, inBackground: Bool, opening: @escaping @Sendable () -> OneShotOpening
    ) -> (PhoneBackground, AppModel) {
        let app = AppModel(client: AppModel.engineClient(ScriptedEngine()), host: StepHost(steps: steps))
        let now = now
        let work = PhoneBackground(
            app: app,
            oneShot: {
                steps.note("open")
                return opening()
            },
            inBackground: { inBackground },
            post: { notices in steps.posted.withLock { $0.append(contentsOf: notices) } },
            defaults: scratchDefaults(), now: { now })
        return (work, app)
    }

    nonisolated func opened(_ engine: ScriptedEngine, steps: Steps) -> OneShotOpening {
        .opened(OneShotEngine(
            connection: engine,
            refresh: { _, deadline in steps.deadlines.withLock { $0.append(deadline) } },
            close: { steps.note("close") }))
    }

    @Test func aRefreshInTheBackgroundSuspendsTheAppsEngineFirst() async {
        let steps = Steps()
        let engine = oneShotEngine(notices: 0)
        let (work, _) = background(steps: steps, inBackground: true) { self.opened(engine, steps: steps) }
        await work.refresh()
        #expect(steps.all == ["suspend", "open", "close"])
        // What is left of the launch's grace: all of it but the moment before the suspension.
        let given = steps.suspensions.withLock { $0 }
        #expect(given.count == 1 && given.allSatisfy {
            $0 <= BackgroundRefresh.launchGrace && $0 > BackgroundRefresh.launchGrace - .seconds(1)
        })
    }

    /// The one-shot engine gets this launch's device token, for the refresh and the relay's wake
    /// alike: push lost on the way is made again with it.
    @Test func theOneShotEngineGetsThisLaunchsToken() async {
        let token = Data([0xAB]).base64EncodedString()
        for wake in [false, true] {
            let steps = Steps()
            let engine = oneShotEngine(notices: 0)
            let (work, app) = background(steps: steps, inBackground: true) { self.opened(engine, steps: steps) }
            await app.push.pushTokenArrived(Data([0xAB]))
            if wake { _ = await work.renewPushOnWake() } else { await work.refresh() }
            let handed = await engine.commands.filter { $0.command == "push.token" }.map { $0.params["token"] }
            #expect(handed == [token], "wake: \(wake)")
        }
    }

    @Test func aRefreshFinishesInTime() async {
        let steps = Steps()
        let engine = oneShotEngine(notices: 0)
        let (work, _) = background(steps: steps, inBackground: true) { self.opened(engine, steps: steps) }
        await work.refresh()
        let deadlines = steps.deadlines.withLock { $0 }
        #expect(!deadlines.isEmpty)
        #expect(deadlines.allSatisfy { $0 <= now.addingTimeInterval(BackgroundRefresh.time) })
    }

    @Test func aRefreshAnnouncesTheNewMail() async {
        let steps = Steps()
        let engine = oneShotEngine(notices: 2)
        let (work, _) = background(steps: steps, inBackground: false) { self.opened(engine, steps: steps) }
        await work.refresh()
        #expect(!steps.all.contains("suspend"))
        #expect(!steps.posted.withLock { $0 }.isEmpty)
    }

    @Test func aRefreshRenewsPushWhenDue() async {
        let steps = Steps()
        let engine = oneShotEngine(notices: 0)
        let (work, app) = background(steps: steps, inBackground: true) { self.opened(engine, steps: steps) }
        #expect(app.push.isPushRenewalDue(now: now))
        await work.refresh()
        #expect(await engine.commands.contains { $0.command == "push.renew" })
        #expect(!app.push.isPushRenewalDue(now: now))
    }

    @Test func aHeldHomeRefreshesNothing() async {
        let steps = Steps()
        let (work, app) = background(steps: steps, inBackground: true) { .held }
        await work.refresh()
        #expect(steps.posted.withLock { $0 }.isEmpty)
        #expect(app.push.isPushRenewalDue(now: now))
    }

    @Test func aWakeInTheBackgroundRenewsPushOnTheOneShotEngine() async {
        let steps = Steps()
        let engine = oneShotEngine(notices: 0)
        let (work, app) = background(steps: steps, inBackground: true) { self.opened(engine, steps: steps) }
        #expect(await work.renewPushOnWake())
        #expect(steps.all == ["suspend", "open", "close"])
        #expect(await engine.commands.contains { $0.command == "push.renew" })
        #expect(!app.push.isPushRenewalDue(now: now))
    }

    @Test func aWakeOnAHeldHomeRenewsNothing() async {
        let steps = Steps()
        let (work, app) = background(steps: steps, inBackground: true) { .held }
        #expect(!(await work.renewPushOnWake()))
        #expect(app.push.isPushRenewalDue(now: now))
    }
}
