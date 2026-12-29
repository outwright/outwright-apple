// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightClient

/// How many ticks a listener read, or progress a call saw.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = 0
    func add() { lock.withLock { seen += 1 } }
    var count: Int { lock.withLock { seen } }
}

/// #240: an engine that says nothing on a command's session for the client's limit ends the call
/// as not answered, so no screen waits for ever. The limit is counted on a clock of the test's
/// (`TestClock`), which moves only as the test says.
@Suite struct AnswerLimitScenarioTests {
    private let limit = Duration.milliseconds(200)

    /// Waits until one wait on the limit sleeps (the call's), then moves the clock by `duration`. The
    /// test first waits for its request to reach the engine, so no reply's limit is still counted.
    private static func pass(_ duration: Duration, on clock: TestClock) async throws {
        try await waitUntilAsync("a limit waiting") { clock.asleep == 1 }
        clock.advance(by: duration)
    }

    @Test(.scenario) func theLimitOnTheEnginesSilence() async throws {
        let engine = ScriptedEngine()
        await engine.holdToNoContract()
        await engine.saysNoAlive()
        let clock = TestClock()
        let silent = TestGate()
        defer { silent.open() }
        let thought = TestGate()
        defer { thought.open() }
        let client = EngineClient(
            connection: engine, name: "test", version: "1", ask: { _ in EngineAnswer(text: "yes") },
            decoder: JSONDecoder(), answerLimit: limit, clock: clock.answerClock)
        _ = try await client.start()

        try await step("a command the engine never answers ends as not answered, and the engine is told to stop it") {
            await engine.setSessionScript { _, _, _ in
                await silent.wait()
                return [ScriptedEngine.result()]
            }
            let call = Task { try await client.run(CommandRequest(command: "mail.list")) }
            try await waitUntilAsync("the command running") { silent.arrived == 1 }
            try await Self.pass(limit, on: clock)
            // It ends while the engine still says nothing: the limit ended it, not the engine.
            let ended = try await finished(call, "the silent command")
            #expect(throws: ClientError.notAnswered) { try ended.get() }
            #expect(!silent.isOpen)
            try await waitUntilAsync("the command cancelled") { await !engine.cancelledCommands.isEmpty }
            #expect(await engine.cancelledCommands.map(\.command) == ["mail.list"])
        }

        try await step("a paused client never gives up a call, and the call is answered once the engine returns") {
            await engine.setSessionScript { _, _, _ in [ScriptedEngine.result()] }
            await engine.suspend()
            await client.pauseAnswers(true)
            let over = Counter()
            let call = Task {
                defer { over.add() }
                return try await client.run(CommandRequest(command: "mail.list"))
            }
            try await waitUntilAsync("the command held") { await engine.heldCommands == 1 }
            // Many limits pass in silence; each time the watch went on waiting (slept again).
            for _ in 0..<3 {
                let before = clock.begun
                try await Self.pass(limit, on: clock)
                try await waitUntilAsync("the limit taken") { clock.begun > before || over.count > 0 }
                #expect(over.count == 0, "the call was given up")
            }
            await engine.resume()
            await client.pauseAnswers(false)
            let ended = try await finished(call, "the held call")
            #expect(throws: Never.self) { try ended.get() }
        }

        try await step("a command the engine says it works on, with progress or alive, is waited for however long in all") {
            for alive in [false, true] {
                let ticks = Counter()
                let steps = 6
                await engine.setSessionScript { _, _, session in
                    for step in 0..<steps {
                        await engine.emit(alive ? ScriptedEngine.alive : ScriptedEngine.progress("step \(step)"), session: session)
                        await engine.broadcast("sync", .object([:]))
                        try? await waitUntilAsync("tick \(step) read") { ticks.count > step }
                        // Most of the limit passes before the next word; all of them together, far more.
                        clock.advance(by: .milliseconds(150))
                    }
                    return [ScriptedEngine.result()]
                }
                let reading = Task {
                    for await event in await client.broadcasts() where event.type == "sync" { ticks.add() }
                }
                defer { reading.cancel() }
                let notes = Counter()
                let call = Task {
                    try await client.run(CommandRequest(command: "mail.search"), progress: { _ in notes.add() })
                }
                let end = try await finished(call, "the working command").get()
                #expect(end.type == "result")
                #expect(notes.count == (alive ? 0 : steps), "alive: \(alive)")
            }
        }

        try await step("a question to the owner stops the clock, and it starts again once answered") {
            await engine.setSessionScript { _, _, session in
                _ = await engine.ask(.object(["id": .string("q1"), "text": .string("Remove?")]), session: session)
                await silent.wait()
                return [ScriptedEngine.result()]
            }
            let arrived = silent.arrived
            let call = Task {
                try await client.run(CommandRequest(command: "accounts.remove"), ask: { _ in
                    await thought.wait()
                    return EngineAnswer(text: "yes")
                })
            }
            try await waitUntilAsync("the owner asked") { thought.arrived == 1 }
            // The owner thinks for three limits: the watch wakes and sleeps again, the call going on.
            let slept = clock.begun
            try await Self.pass(limit * 3, on: clock)
            try await waitUntilAsync("the limit waiting again") { clock.begun > slept && clock.asleep == 1 }
            thought.open()
            try await waitUntilAsync("the command waiting after its answer") { silent.arrived > arrived }
            // The limit after the answer ends it, while the engine still says nothing.
            try await Self.pass(limit, on: clock)
            let ended = try await finished(call, "the question's command")
            #expect(throws: ClientError.notAnswered) { try ended.get() }
        }

        try await step("a settings request the engine never answers ends as not answered") {
            await engine.setSettingsScript { _ in
                await silent.wait()
                return .null
            }
            let arrived = silent.arrived
            let read = Task { _ = try await client.settingsSnapshot() }
            try await waitUntilAsync("the read at the engine") { silent.arrived == arrived + 1 }
            try await Self.pass(limit, on: clock)
            let readEnded = try await finished(read, "the read")
            #expect(throws: ClientError.notAnswered) { try readEnded.get() }
            let set = Task { _ = try await client.setSetting("mail.images", to: true) }
            try await waitUntilAsync("the change at the engine") { silent.arrived == arrived + 2 }
            try await Self.pass(limit, on: clock)
            let setEnded = try await finished(set, "the change")
            #expect(throws: ClientError.notAnswered) { try setEnded.get() }
        }

        try await step("a limit woken late starts again, one woken on time is up") {
            // swiftlint:disable:next no_test_clock - an instant to count from; nothing waits on it
            let due = ContinuousClock.now
            let late = due + .seconds(10)
            #expect(EngineClient.limit(due: due, wokeAt: late, limit: .seconds(30)) == late + .seconds(30))
            #expect(EngineClient.limit(due: due, wokeAt: due + .milliseconds(5), limit: .seconds(30)) == nil)
        }

        try await step("a session never opened and a handshake never answered end as not answered") {
            await engine.answerNoSessions()
            let call = Task { try await client.run(CommandRequest(command: "mail.list")) }
            try await Self.pass(limit, on: clock)
            let ended = try await finished(call, "the command without a session")
            #expect(throws: ClientError.notAnswered) { try ended.get() }

            let mute = ScriptedEngine()
            await mute.answerNoHandshake()
            let other = TestClock()
            let hello = EngineClient(
                connection: mute, name: "test", version: "1", ask: nil, decoder: JSONDecoder(),
                answerLimit: limit, clock: other.answerClock)
            let starting = Task { _ = try await hello.start() }
            try await Self.pass(limit, on: other)
            let startEnded = try await finished(starting, "the handshake")
            #expect(throws: ClientError.notAnswered) { try startEnded.get() }
        }
    }
}
