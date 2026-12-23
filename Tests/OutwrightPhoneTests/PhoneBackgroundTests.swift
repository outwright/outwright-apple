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
        steps: Steps, inBackground: Bool, tasks: StepTasks? = nil, deadline: TestGate? = nil,
        openGate: TestGate? = nil, opening: @escaping @Sendable () -> OneShotOpening
    ) -> (PhoneBackground, AppModel) {
        let app = AppModel(client: AppModel.engineClient(ScriptedEngine()), host: StepHost(steps: steps))
        let now = now
        let work = PhoneBackground(
            app: app,
            oneShot: {
                await openGate?.wait()
                steps.note("open")
                return opening()
            },
            inBackground: { inBackground },
            post: { notices in steps.posted.withLock { $0.append(contentsOf: notices) } },
            defaults: scratchDefaults(), now: { now },
            tasks: { tasks ?? StepTasks(steps: nil) },
            wait: { _ in
                // Without a gate the deadline never comes in the test: the wait ends with its task.
                guard let deadline else { return await untilCancelled() }
                await deadline.wait()
                steps.note("deadline")
            })
        return (work, app)
    }

    nonisolated func opened(_ engine: ScriptedEngine, steps: Steps) -> OneShotOpening {
        .opened(OneShotEngine(
            connection: engine,
            refresh: { _, deadline in steps.deadlines.withLock { $0.append(deadline) } },
            close: {
                await engine.close()
                steps.note("close")
            },
            interrupt: { steps.note("interrupt") }))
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

    /// iOS launches the app into the background for more than a refresh or the relay's wake: no scene
    /// says so, and the engine is suspended as soon as it answers, or fails to, so no file stays locked
    /// when iOS suspends the app (#332). Push's work waits for the return to the front.
    @Test func aLaunchIntoTheBackgroundSuspendsTheAppsEngine() async throws {
        let trip: @MainActor (AppModel) -> Void = { app in
            app.sceneChanged(toActive: false, grace: BackgroundRefresh.launchGrace)
        }
        let steps = Steps()
        let engine = oneShotEngine(notices: 0)
        let app = AppModel(client: AppModel.engineClient(engine), host: StepHost(steps: steps))
        await app.launchOnEngine(
            token: { Data([0xAB]) }, defaults: scratchDefaults(), inBackground: { true }, toBackground: trip)
        try await waitUntil("the engine suspended") { steps.all == ["suspend"] }
        #expect(steps.suspensions.withLock { $0 }.allSatisfy { $0 <= BackgroundRefresh.launchGrace })
        #expect(!(await engine.commands.contains { $0.command == "push.token" }))

        // The return to the front reads what the launch could not, and hands the token.
        await app.sceneChanged(toActive: true).value
        try await waitUntilAsync("the token handed and the accounts read on the return") {
            let asked = await engine.commands.map(\.command)
            return asked.contains("push.token") && asked.contains("accounts.list")
        }
        #expect(steps.all == ["suspend", "resume"])

        // A start that fails may have started the engine all the same.
        let failing = Steps()
        let closed = oneShotEngine(notices: 0)
        await closed.close()
        let failed = AppModel(client: AppModel.engineClient(closed), host: StepHost(steps: failing))
        await failed.launchOnEngine(
            token: { nil }, defaults: scratchDefaults(), inBackground: { true }, toBackground: trip)
        try await waitUntil("the engine whose start failed suspended") { failing.all == ["suspend"] }

        // A launch in front suspends nothing and hands the token at once.
        let front = Steps()
        let shown = oneShotEngine(notices: 0)
        let inFront = AppModel(client: AppModel.engineClient(shown), host: StepHost(steps: front))
        await inFront.launchOnEngine(
            token: { Data([0xAB]) }, defaults: scratchDefaults(), inBackground: { false }, toBackground: trip)
        #expect(front.all.isEmpty)
        #expect(await shown.commands.contains { $0.command == "push.token" })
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
        // The engine's close still fits in the refresh's time after the last account's deadline.
        #expect(deadlines.allSatisfy {
            $0 <= now.addingTimeInterval(BackgroundRefresh.time - BackgroundRefresh.closeReserve)
        })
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

    // MARK: - #301: the work's window

    /// The one-shot engine is held under a background task of its own, begun before the engine
    /// opens and ended only once it has closed, for a refresh and the relay's wake alike.
    @Test func theOneShotEngineIsHeldUnderABackgroundTask() async {
        for wake in [false, true] {
            let steps = Steps()
            let engine = oneShotEngine(notices: 0)
            let tasks = StepTasks(steps: steps)
            let (work, _) = background(steps: steps, inBackground: true, tasks: tasks) {
                self.opened(engine, steps: steps)
            }
            if wake { _ = await work.renewPushOnWake() } else { await work.refresh() }
            #expect(steps.all == ["begin", "suspend", "open", "close", "end"], "wake: \(wake)")
        }
    }

    /// An engine that never answers is interrupted and closed at the work's deadline, and the
    /// background task ends after the close, for a refresh and the relay's wake alike.
    @Test func anEngineThatNeverAnswersIsClosedAtTheDeadline() async throws {
        for wake in [false, true] {
            let steps = Steps()
            let engine = oneShotEngine(notices: 0)
            await engine.answerNoHandshake()
            let deadline = TestGate()
            defer { deadline.open() }
            let tasks = StepTasks(steps: steps)
            let (work, _) = background(steps: steps, inBackground: true, tasks: tasks, deadline: deadline) {
                self.opened(engine, steps: steps)
            }
            let running = Task { @MainActor in
                if wake { _ = await work.renewPushOnWake() } else { await work.refresh() }
            }
            try await waitUntil("the work waiting for its deadline") { deadline.arrived > 0 && steps.all.contains("open") }
            deadline.open()
            _ = try await finished(running, "the work, past its deadline")
            #expect(steps.all == ["begin", "suspend", "open", "deadline", "interrupt", "close", "end"], "wake: \(wake)")
        }
    }

    /// iOS ending the background task closes the engine under way at once.
    @Test func iOSEndingTheTaskClosesTheEngine() async throws {
        let steps = Steps()
        let engine = oneShotEngine(notices: 0)
        await engine.answerNoHandshake()
        let tasks = StepTasks(steps: steps)
        let (work, _) = background(steps: steps, inBackground: true, tasks: tasks) { self.opened(engine, steps: steps) }
        let running = Task { @MainActor in await work.renewPushOnWake() }
        try await waitUntil("the engine open") { steps.all.contains("open") && tasks.expired != nil }
        tasks.expired?()
        #expect(try await finished(running, "the wake, its task ended") == .success(false))
        #expect(steps.all.contains("close"))
        #expect(steps.all.firstIndex(of: "interrupt") ?? .max < steps.all.firstIndex(of: "close") ?? 0)
        // The task ends only once the engine has closed: iOS may suspend the app the moment it ends.
        #expect(steps.all.firstIndex(of: "close") ?? .max < steps.all.firstIndex(of: "end") ?? 0)
    }

    /// iOS ending the task while the engine is still opening: the open is waited for and the
    /// engine closed before the task ends.
    @Test func iOSEndingTheTaskWhileTheEngineOpensClosesItFirst() async throws {
        let steps = Steps()
        let engine = oneShotEngine(notices: 0)
        let opening = TestGate()
        defer { opening.open() }
        let tasks = StepTasks(steps: steps)
        let (work, _) = background(steps: steps, inBackground: true, tasks: tasks, openGate: opening) {
            self.opened(engine, steps: steps)
        }
        let running = Task { @MainActor in await work.renewPushOnWake() }
        try await waitUntil("the engine opening") { opening.arrived > 0 && tasks.expired != nil }
        tasks.expired?()
        opening.open()
        #expect(try await finished(running, "the wake, its task ended") == .success(false))
        #expect(steps.all.firstIndex(of: "close") ?? .max < steps.all.firstIndex(of: "end") ?? 0, "\(steps.all)")
    }

    /// An engine whose open finishes after iOS ended the task, before the window's end has run, is
    /// closed and never handed to the work: iOS's time is up from its expiry handler on.
    @Test func anEngineOpenedAfterIOSEndedTheTaskIsClosedNotHandedOn() async throws {
        let steps = Steps()
        let engine = oneShotEngine(notices: 0)
        let gate = TestGate()
        defer { gate.open() }
        let window = OneShotWindow {
            await gate.wait()
            return self.opened(engine, steps: steps)
        }
        let opening = Task { await window.opening() }
        try await waitUntil("the engine opening") { gate.arrived > 0 }
        window.interrupt()
        gate.open()
        let opened = try await finished(opening, "the open, after iOS ended the task")
        if case .success(.failed) = opened {} else { Issue.record("handed on: \(opened)") }
        #expect(steps.all == ["interrupt", "close"])
    }
}

/// UIKit's background task as a test sees it: its begin and end noted, and its expiry fired by hand.
@MainActor
final class StepTasks: GraceTasks {
    let steps: Steps?
    private(set) var expired: (@MainActor () -> Void)?

    init(steps: Steps?) {
        self.steps = steps
    }

    var remaining: TimeInterval { 30 }

    func begin(expired: @escaping @MainActor () -> Void) -> Bool {
        steps?.note("begin")
        self.expired = expired
        return true
    }

    func end() {
        steps?.note("end")
    }
}
