// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightPhone
@testable import OutwrightUI

/// The background work the phone does for one iOS launch: the refresh, the relay's wake, the
/// one-shot engine's window.
@MainActor
@Suite struct PhoneBackgroundScenarioTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// The app's background work, its own engine started when iOS launched it into the background
    /// (as a launch there starts it), so what the trip to the background asks of it is answered.
    func background(
        steps: Steps, inBackground: Bool, log: PhoneLog? = nil, tasks: StepTasks? = nil, deadline: TestGate? = nil,
        openGate: TestGate? = nil, opening: @escaping @Sendable () -> OneShotOpening
    ) async -> (PhoneBackground, AppModel) {
        let app = AppModel(client: AppModel.engineClient(ScriptedEngine()), host: StepHost(steps: steps))
        if inBackground { await app.startEngine() }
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
            defaults: scratchDefaults(), log: log, now: { now },
            tasks: { tasks ?? StepTasks(steps: nil) },
            wait: { _ in
                // Without a gate the deadline never comes in the test: the wait ends with its task.
                guard let deadline else { return await untilCancelled() }
                await deadline.wait()
                steps.note("deadline")
            })
        return (work, app)
    }

    /// The app's model on `engine` for a launch, on a grace clock that stands still so none of the
    /// grace passes before the suspension.
    func launchedApp(engine: ScriptedEngine, steps: Steps) -> AppModel {
        let app = AppModel(client: AppModel.engineClient(engine), host: StepHost(steps: steps))
        let instant = app.graceClock()
        app.graceClock = { instant }
        return app
    }

    /// The app's trip to the background, as a launch there makes it, with the launch's grace.
    static let trip: @MainActor (AppModel) -> Void = { app in
        app.sceneChanged(toActive: false, grace: BackgroundRefresh.launchGrace)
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

    @Test(.scenario) func theRefreshTheWakeAndTheWindow() async throws {
        try await step("a refresh in the background suspends the app's engine first, with all the launch's grace") {
            let steps = Steps()
            let engine = oneShotEngine(notices: 0)
            let (work, app) = await background(steps: steps, inBackground: true) { self.opened(engine, steps: steps) }
            // The clock the grace is counted in stands still at one reading, so none of it passes
            // before the suspension.
            let instant = app.graceClock()
            app.graceClock = { instant }
            await work.refresh()
            #expect(steps.all == ["suspend", "open", "close"])
            #expect(steps.suspensions.withLock { $0 } == [BackgroundRefresh.launchGrace])
        }

        try await step("a launch into the background for anything else suspends the engine as soon as it answers") {
            let steps = Steps()
            let engine = oneShotEngine(notices: 0)
            let app = launchedApp(engine: engine, steps: steps)
            // The start's reading of the accounts never ends meanwhile: the suspension waits for none of it.
            engine.hold("accounts.list", times: .max)
            defer { engine.release("accounts.list") }
            let launch = Task { @MainActor in
                await app.launchOnEngine(token: { Data([0xAB]) }, inBackground: { true }, toBackground: Self.trip)
            }
            try await engine.whenHeld("accounts.list")
            try await waitUntil("the engine suspended") { steps.all == ["suspend"] }
            #expect(steps.suspensions.withLock { $0 } == [BackgroundRefresh.launchGrace])
            engine.release("accounts.list")
            _ = try await finished(launch, "the launch")
            // Push's work at launch waits for the return to the front: a suspended engine answers none of it.
            #expect(!(await engine.commands.contains { $0.command == "push.token" }))
            await app.sceneChanged(toActive: true).value
            try await waitUntilAsync("the token handed on the return") {
                await engine.commands.contains { $0.command == "push.token" }
            }
            #expect(steps.all == ["suspend", "resume"])
        }

        try await step("a return while the launch in the background reads reads it again") {
            let steps = Steps()
            let engine = oneShotEngine(notices: 0)
            let app = launchedApp(engine: engine, steps: steps)
            engine.hold("accounts.list", times: .max)
            defer { engine.release("accounts.list") }
            let launch = Task { @MainActor in
                await app.launchOnEngine(token: { nil }, inBackground: { true }, toBackground: Self.trip)
            }
            try await engine.whenHeld("accounts.list")
            try await waitUntil("the engine suspended") { steps.all == ["suspend"] }
            // The zone is told only by a start's reading, which a return reads again when it was cut short.
            try await waitUntilAsync("the launch's reading told the zone") {
                await engine.commands.count { $0.command == "sync.zone_changed" } == 1
            }
            let back = app.sceneChanged(toActive: true)
            try await waitUntilAsync("the reading done again on the return") {
                await engine.commands.count { $0.command == "sync.zone_changed" } == 2
            }
            engine.release("accounts.list")
            _ = try await finished(launch, "the launch")
            await back.value
        }

        try await step("a launch into the background whose start fails still sends the engine there") {
            let steps = Steps()
            let engine = oneShotEngine(notices: 0)
            await engine.close()
            let app = launchedApp(engine: engine, steps: steps)
            await app.launchOnEngine(token: { nil }, inBackground: { true }, toBackground: Self.trip)
            #expect(app.engineStatus == .gone)
            try await waitUntil("the engine suspended") { steps.all == ["suspend"] }
        }

        try await step("a launch in front suspends nothing and hands the token at once") {
            let steps = Steps()
            let engine = oneShotEngine(notices: 0)
            let app = AppModel(client: AppModel.engineClient(engine), host: StepHost(steps: steps))
            await app.launchOnEngine(token: { Data([0xAB]) }, defaults: scratchDefaults(), inBackground: { false })
            #expect(steps.all.isEmpty)
            #expect(await engine.commands.contains { $0.command == "push.token" })
        }

        try await step("the one-shot engine gets this launch's token, for a refresh and a wake alike") {
            let token = Data([0xAB]).base64EncodedString()
            for wake in [false, true] {
                let steps = Steps()
                let engine = oneShotEngine(notices: 0)
                let (work, app) = await background(steps: steps, inBackground: true) {
                    self.opened(engine, steps: steps)
                }
                await app.push.pushTokenArrived(Data([0xAB]))
                if wake { _ = await work.renewPushOnWake() } else { await work.refresh() }
                let handed = await engine.commands.filter { $0.command == "push.token" }.map { $0.params["token"] }
                #expect(handed == [token], "wake: \(wake)")
            }
        }

        try await step("a refresh finishes in time, announces the new mail and renews push when due") {
            let steps = Steps()
            let engine = oneShotEngine(notices: 2)
            let (work, app) = await background(steps: steps, inBackground: false) { self.opened(engine, steps: steps) }
            #expect(app.push.isPushRenewalDue(now: now))
            await work.refresh()
            let deadlines = steps.deadlines.withLock { $0 }
            #expect(!deadlines.isEmpty)
            // The engine's close still fits in the refresh's time after the last account's deadline.
            #expect(deadlines.allSatisfy {
                $0 <= now.addingTimeInterval(BackgroundRefresh.time - BackgroundRefresh.closeReserve)
            })
            #expect(!steps.all.contains("suspend"))
            #expect(!steps.posted.withLock { $0 }.isEmpty)
            #expect(await engine.commands.contains { $0.command == "push.renew" })
            #expect(!app.push.isPushRenewalDue(now: now))
        }

        try await step("a held home refreshes and renews nothing") {
            let steps = Steps()
            let (work, app) = await background(steps: steps, inBackground: true) { .held }
            await work.refresh()
            #expect(steps.posted.withLock { $0 }.isEmpty)
            #expect(!(await work.renewPushOnWake()))
            #expect(app.push.isPushRenewalDue(now: now))
        }

        try await step("a wake in the background renews push on the one-shot engine") {
            let steps = Steps()
            let engine = oneShotEngine(notices: 0)
            let (work, app) = await background(steps: steps, inBackground: true) { self.opened(engine, steps: steps) }
            #expect(await work.renewPushOnWake())
            #expect(steps.all == ["suspend", "open", "close"])
            #expect(await engine.commands.contains { $0.command == "push.renew" })
            #expect(!app.push.isPushRenewalDue(now: now))
        }

        try await step("a refresh and a wake whose engine does not open are noted in the log") {
            let folder = PhoneLogFolder()
            defer { folder.remove() }
            let (work, _) = await background(steps: Steps(), inBackground: true, log: folder.log) {
                .failed(cause: "noHome")
            }
            await work.refresh()
            #expect(!(await work.renewPushOnWake()))
            #expect(folder.entries().count == 2)
        }

        try await step("the one-shot engine is held under a background task, ended only once it has closed") {
            for wake in [false, true] {
                let steps = Steps()
                let engine = oneShotEngine(notices: 0)
                let (work, _) = await background(steps: steps, inBackground: true, tasks: StepTasks(steps: steps)) {
                    self.opened(engine, steps: steps)
                }
                if wake { _ = await work.renewPushOnWake() } else { await work.refresh() }
                #expect(steps.all == ["begin", "suspend", "open", "close", "end"], "wake: \(wake)")
            }
        }

        try await step("an engine that never answers is closed at the deadline") {
            for wake in [false, true] {
                let steps = Steps()
                let engine = oneShotEngine(notices: 0)
                await engine.answerNoHandshake()
                let deadline = TestGate()
                defer { deadline.open() }
                let (work, _) = await background(
                    steps: steps, inBackground: true, tasks: StepTasks(steps: steps), deadline: deadline
                ) { self.opened(engine, steps: steps) }
                let running = Task { @MainActor in
                    if wake { _ = await work.renewPushOnWake() } else { await work.refresh() }
                }
                try await waitUntil("the work waiting for its deadline") {
                    deadline.arrived > 0 && steps.all.contains("open")
                }
                deadline.open()
                _ = try await finished(running, "the work, past its deadline")
                #expect(
                    steps.all == ["begin", "suspend", "open", "deadline", "interrupt", "close", "end"], "wake: \(wake)")
            }
        }

        try await step("iOS ending the task closes the engine, also while it opens (closed first)") {
            let steps = Steps()
            let engine = oneShotEngine(notices: 0)
            await engine.answerNoHandshake()
            let tasks = StepTasks(steps: steps)
            let (work, _) = await background(steps: steps, inBackground: true, tasks: tasks) {
                self.opened(engine, steps: steps)
            }
            let running = Task { @MainActor in await work.renewPushOnWake() }
            try await waitUntil("the engine open") { steps.all.contains("open") && tasks.expired != nil }
            tasks.expired?()
            #expect(try await finished(running, "the wake, its task ended") == .success(false))
            let order = steps.all
            #expect(order.firstIndex(of: "interrupt") ?? .max < order.firstIndex(of: "close") ?? 0)
            // The task ends only once the engine has closed: iOS may suspend the app the moment it ends.
            #expect(order.firstIndex(of: "close") ?? .max < order.firstIndex(of: "end") ?? 0)

            let slowSteps = Steps()
            let slowEngine = oneShotEngine(notices: 0)
            let opening = TestGate()
            defer { opening.open() }
            let slowTasks = StepTasks(steps: slowSteps)
            let (slowWork, _) = await background(
                steps: slowSteps, inBackground: true, tasks: slowTasks, openGate: opening
            ) { self.opened(slowEngine, steps: slowSteps) }
            let slow = Task { @MainActor in await slowWork.renewPushOnWake() }
            try await waitUntil("the engine opening") { opening.arrived > 0 && slowTasks.expired != nil }
            slowTasks.expired?()
            opening.open()
            #expect(try await finished(slow, "the wake, its task ended") == .success(false))
            let slowOrder = slowSteps.all
            #expect(slowOrder.firstIndex(of: "close") ?? .max < slowOrder.firstIndex(of: "end") ?? 0, "\(slowOrder)")
        }

        try await step("an engine opened after iOS ended the task is closed, not handed on") {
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
}
