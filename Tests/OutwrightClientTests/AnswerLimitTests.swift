// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightClient

/// #240: an engine that says nothing on a command's session for the client's limit ends the call
/// as not answered, so no screen waits for ever. The limit is counted on a clock of the test's
/// (`TestClock`), which moves only as the test says.
@Suite struct AnswerLimitTests {
    private let limit = Duration.milliseconds(200)

    private func client(_ engine: ScriptedEngine, _ clock: TestClock) async throws -> EngineClient {
        await engine.holdToNoContract()
        await engine.saysNoAlive()
        let client = EngineClient(
            connection: engine, name: "test", version: "1", ask: { _ in EngineAnswer(text: "yes") },
            decoder: JSONDecoder(), answerLimit: limit, clock: clock.answerClock)
        _ = try await client.start()
        return client
    }

    /// Waits until one wait on the limit sleeps (the call's), then moves the clock by `duration`. The
    /// test first waits for its request to reach the engine, so no reply's limit is still counted.
    private static func pass(_ duration: Duration, on clock: TestClock) async throws {
        try await waitUntilAsync("a limit waiting") { clock.asleep == 1 }
        clock.advance(by: duration)
    }

    @Test func aCommandTheEngineNeverAnswersEndsAsNotAnswered() async throws {
        let engine = ScriptedEngine()
        let silent = TestGate()
        defer { silent.open() }
        await engine.setSessionScript { _, _, _ in
            await silent.wait()
            return [ScriptedEngine.result()]
        }
        let clock = TestClock()
        let client = try await client(engine, clock)
        let call = Task { try await client.run(CommandRequest(command: "mail.list")) }
        try await waitUntilAsync("the command running") { silent.arrived == 1 }
        try await Self.pass(limit, on: clock)
        // It ends while the engine still says nothing: the limit ended it, not the engine.
        let ended = try await finished(call)
        #expect(throws: ClientError.notAnswered) { try ended.get() }
        #expect(!silent.isOpen)
        // The engine is told to stop the command.
        try await waitUntilAsync("the command cancelled") { await !engine.cancelledCommands.isEmpty }
        #expect(await engine.cancelledCommands.map(\.command) == ["mail.list"])
    }

    /// Each word the engine says on the session starts the limit again: a command that keeps saying
    /// where it is (`progress`), or that the engine is at work on it (`alive`, which is no progress
    /// of the command's), is waited for however long it takes in all. Each word is followed by a
    /// broadcast the test waits for, so the client has read the word before the clock moves.
    @Test(arguments: [false, true])
    func aCommandTheEngineSaysItIsAtWorkOnIsWaitedFor(alive: Bool) async throws {
        let engine = ScriptedEngine()
        let clock = TestClock()
        let ticks = Ticks()
        let steps = 10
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
        let client = try await client(engine, clock)
        let reading = Task {
            for await event in await client.broadcasts() where event.type == "sync" { ticks.add() }
        }
        defer { reading.cancel() }
        let notes = NotesSeen()
        let call = Task {
            try await client.run(CommandRequest(command: "mail.search"), progress: { _ in notes.add() })
        }
        let end = try await finished(call).get()
        #expect(end.type == "result")
        #expect(notes.count == (alive ? 0 : steps))
    }

    /// An engine that does not even open a session for the command ends the call as not answered.
    @Test func aSessionNeverOpenedEndsAsNotAnswered() async throws {
        let engine = ScriptedEngine()
        let clock = TestClock()
        let client = try await client(engine, clock)
        await engine.answerNoSessions()
        let call = Task { try await client.run(CommandRequest(command: "mail.list")) }
        try await Self.pass(limit, on: clock)
        let ended = try await finished(call)
        #expect(throws: ClientError.notAnswered) { try ended.get() }
    }

    /// A question to the owner stops the clock: however long the owner takes, the command is not
    /// ended (a question that never stopped the clock ends it while the owner thinks). Once the
    /// owner answered the clock starts again: a command quiet for the limit after that ends as not
    /// answered (a clock that never started again waits for the engine's silence to end).
    @Test func aQuestionStopsTheClockAndItStartsAgainOnceAnswered() async throws {
        let engine = ScriptedEngine()
        let silent = TestGate()
        defer { silent.open() }
        await engine.setSessionScript { _, _, session in
            _ = await engine.ask(.object(["id": .string("q1"), "text": .string("Remove?")]), session: session)
            await silent.wait()
            return [ScriptedEngine.result()]
        }
        let clock = TestClock()
        let client = try await client(engine, clock)
        let thought = TestGate()
        defer { thought.open() }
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
        try await waitUntilAsync("the command waiting after its answer") { silent.arrived == 1 }
        // The limit after the answer ends it, while the engine still says nothing.
        try await Self.pass(limit, on: clock)
        let ended = try await finished(call)
        #expect(throws: ClientError.notAnswered) { try ended.get() }
        #expect(!silent.isOpen)
    }

    @Test func aQuestionToTheOwnerStopsTheClock() async throws {
        let engine = ScriptedEngine()
        await engine.setSessionScript { _, _, session in
            _ = await engine.ask(.object(["id": .string("q1"), "text": .string("Remove?")]), session: session)
            return [ScriptedEngine.result()]
        }
        let clock = TestClock()
        let client = try await client(engine, clock)
        let thought = TestGate()
        defer { thought.open() }
        let call = Task {
            try await client.run(CommandRequest(command: "accounts.remove"), ask: { _ in
                await thought.wait()
                return EngineAnswer(text: "yes")
            })
        }
        try await waitUntilAsync("the owner asked") { thought.arrived == 1 }
        let slept = clock.begun
        try await Self.pass(limit * 3, on: clock)
        try await waitUntilAsync("the limit waiting again") { clock.begun > slept && clock.asleep == 1 }
        thought.open()
        let end = try await finished(call).get()
        #expect(end.type == "result")
    }

    /// A settings request the engine never answers ends as not answered, as a command does.
    @Test func aSettingsRequestTheEngineNeverAnswersEndsAsNotAnswered() async throws {
        let engine = ScriptedEngine()
        let silent = TestGate()
        defer { silent.open() }
        await engine.setSettingsScript { _ in
            await silent.wait()
            return .null
        }
        let clock = TestClock()
        let client = try await client(engine, clock)
        let read = Task { _ = try await client.settingsSnapshot() }
        // The request reached the engine, so the only limit left waiting is its watch's.
        try await waitUntilAsync("the read at the engine") { silent.arrived == 1 }
        try await Self.pass(limit, on: clock)
        let readEnded = try await finished(read)
        #expect(throws: ClientError.notAnswered) { try readEnded.get() }
        let set = Task { _ = try await client.setSetting("mail.images", to: true) }
        try await waitUntilAsync("the change at the engine") { silent.arrived == 2 }
        try await Self.pass(limit, on: clock)
        let setEnded = try await finished(set)
        #expect(throws: ClientError.notAnswered) { try setEnded.get() }
    }

    /// A request's limit whose sleep ended late (the app frozen, the device asleep) starts again from
    /// waking; one that ended on time is up.
    @Test func aLimitWokenLateStartsAgain() {
        // swiftlint:disable:next no_test_clock - an instant to count from; nothing waits on it
        let due = ContinuousClock.now
        let late = due + .seconds(10)
        #expect(EngineClient.limit(due: due, wokeAt: late, limit: .seconds(30)) == late + .seconds(30))
        #expect(EngineClient.limit(due: due, wokeAt: due + .milliseconds(5), limit: .seconds(30)) == nil)
    }

    /// A handshake the engine never answers ends as not answered.
    @Test func aHandshakeTheEngineNeverAnswersEndsAsNotAnswered() async throws {
        let engine = ScriptedEngine()
        await engine.answerNoHandshake()
        let clock = TestClock()
        let client = EngineClient(
            connection: engine, name: "test", version: "1", ask: nil, decoder: JSONDecoder(),
            answerLimit: limit, clock: clock.answerClock)
        let started = Task { _ = try await client.start() }
        try await Self.pass(limit, on: clock)
        let startEnded = try await finished(started)
        #expect(throws: ClientError.notAnswered) { try startEnded.get() }
    }
}

/// A clock that moves only when the test moves it: its sleeps end when it passes their instant,
/// or when their task is cancelled.
final class TestClock: @unchecked Sendable {
    private struct Sleeper {
        let id: Int
        let due: ContinuousClock.Instant
        let wake: CheckedContinuation<Void, Never>
    }

    private let lock = NSLock()
    // swiftlint:disable:next no_test_clock - a clock the test moves by hand starts from a real instant
    private var current = ContinuousClock.now
    private var sleepers: [Sleeper] = []
    private var made = 0

    var now: ContinuousClock.Instant { lock.withLock { current } }
    /// How many sleeps wait.
    var asleep: Int { lock.withLock { sleepers.count } }
    /// How many sleeps began.
    var begun: Int { lock.withLock { made } }

    var answerClock: AnswerClock {
        // swiftlint:disable:next no_test_clock - the hand-moved clock's own sleep
        AnswerClock(now: { self.now }, sleep: { due in await self.sleep(until: due) })
    }

    func sleep(until due: ContinuousClock.Instant) async {
        let id = lock.withLock { () -> Int in
            made += 1
            return made
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (wake: CheckedContinuation<Void, Never>) in
                let now = lock.withLock { () -> Bool in
                    if due <= current || Task.isCancelled { return true }
                    sleepers.append(Sleeper(id: id, due: due, wake: wake))
                    return false
                }
                if now { wake.resume() }
            }
        } onCancel: {
            self.wake { $0.id == id }
        }
    }

    /// Moves the clock on; every sleep due by then ends.
    func advance(by duration: Duration) {
        let now = lock.withLock { () -> ContinuousClock.Instant in
            current += duration
            return current
        }
        wake { $0.due <= now }
    }

    private func wake(_ which: (Sleeper) -> Bool) {
        let woken = lock.withLock { () -> [Sleeper] in
            let ending = sleepers.filter(which)
            sleepers.removeAll(where: which)
            return ending
        }
        for sleeper in woken { sleeper.wake.resume() }
    }
}

/// How many ticks a listener read.
private final class Ticks: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = 0
    func add() { lock.withLock { seen += 1 } }
    var count: Int { lock.withLock { seen } }
}

/// Counts the progress a call saw.
private final class NotesSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = 0
    func add() { lock.withLock { seen += 1 } }
    var count: Int { lock.withLock { seen } }
}
