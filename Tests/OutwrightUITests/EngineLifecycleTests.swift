// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightUI

/// A started engine in memory: whether it is suspended, how often it was resumed, and resumes that
/// find the home held (another process's engine took it while this one was suspended).
private final class MemoryEngine: StartedEngine {
    private struct State {
        var suspended = false
        var resumes = 0
        var heldResumes = 0
        var closed = false
    }

    private let state = Mutex(State())
    private let suspendGate: SuspendGate?

    init(heldResumes: Int = 0, suspendGate: SuspendGate? = nil) {
        state.withLock { $0.heldResumes = heldResumes }
        self.suspendGate = suspendGate
    }

    var suspended: Bool { state.withLock { $0.suspended } }
    var resumes: Int { state.withLock { $0.resumes } }

    func connection() throws(EngineHostFailure) -> any EngineConnection {
        ScriptedEngine()
    }

    func suspend(grace: Duration) async throws(EngineHostFailure) {
        await suspendGate?.wait()
        state.withLock { $0.suspended = true }
    }

    func resume() async throws(EngineHostFailure) {
        let held = state.withLock { state -> Bool in
            state.resumes += 1
            guard state.heldResumes > 0 else {
                state.suspended = false
                return false
            }
            state.heldResumes -= 1
            return true
        }
        if held { throw .running }
    }

    func refresh(account: String, deadline: Date) async {}
    func interrupt() {}

    func close() {
        state.withLock { $0.closed = true }
    }
}

/// Holds whoever waits on it until the test lets them go.
private actor SuspendGate {
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var waiters = 0

    func wait() async {
        if open { return }
        waiters += 1
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        open = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

/// A clock that moves only as the lifecycle waits on it, or as a start takes its time: the patience
/// runs out after the tries it allows, however busy the machine.
private final class JumpClock: Sendable {
    // swiftlint:disable:next no_test_clock - a clock the test moves by hand starts from a real instant
    private let start = ContinuousClock.now
    private let moved = Mutex(Duration.zero)

    func advance(by time: Duration) { moved.withLock { $0 += time } }

    var lifecycle: LifecycleClock {
        LifecycleClock(
            now: { self.start.advanced(by: self.moved.withLock { $0 }) },
            sleep: { self.advance(by: $0) })
    }
}

/// Counts the starts asked for, answering `.running` for the first `held` of them; each start takes
/// `takes` of the clock.
private final class Starts: Sendable {
    private let count = Mutex(0)
    private let held: Int
    let engine: MemoryEngine
    let clock = JumpClock()
    private let takes: Duration

    init(held: Int, engine: MemoryEngine = MemoryEngine(), takes: Duration = .zero) {
        self.held = held
        self.engine = engine
        self.takes = takes
    }

    var made: Int { count.withLock { $0 } }

    func start() -> Result<any StartedEngine, EngineHostFailure> {
        let number = count.withLock { count in
            count += 1
            return count
        }
        clock.advance(by: takes)
        return number <= held ? .failure(.running) : .success(engine)
    }
}

private func lifecycle(_ starts: Starts, patience: Duration = .seconds(5)) -> EngineLifecycle {
    EngineLifecycle(
        start: { starts.start() }, once: { .failure(EngineHostFailure(reason: "no one-shot")) },
        retry: .milliseconds(5), patience: patience, clock: starts.clock.lifecycle)
}

@Suite struct EngineLifecycleTests {
    /// The notification extension holds the home for a moment: the app's start waits for it.
    @Test func aStartOnAHomeHeldElsewhereIsTriedAgainUntilItIsLetGo() async throws {
        let starts = Starts(held: 3)
        let engine = lifecycle(starts)
        _ = try await engine.connection()
        #expect(starts.made == 4)
    }

    /// The patience counts the time the tries take too: 20 ms each and 5 ms between them leave
    /// room for three in 50 ms.
    @Test func aStartOnAHomeHeldTooLongFailsAsHeld() async {
        let starts = Starts(held: .max, takes: .milliseconds(20))
        let engine = lifecycle(starts, patience: .milliseconds(50))
        await #expect(throws: EngineHostFailure.running) { _ = try await engine.connection() }
        #expect(starts.made == 3)
    }

    /// The extension took the home while the app was in the background: the return to the front
    /// waits for it and resumes the engine.
    @Test func aResumeOnAHomeHeldElsewhereIsTriedAgain() async throws {
        let starts = Starts(held: 0, engine: MemoryEngine(heldResumes: 2))
        let engine = lifecycle(starts)
        _ = try await engine.connection()
        try await engine.suspend(grace: .zero)
        try await engine.resume()
        #expect(starts.engine.resumes == 3)
        #expect(!starts.engine.suspended)
    }

    @Test func aResumeOnAHomeHeldTooLongFailsAsHeld() async throws {
        let starts = Starts(held: 0, engine: MemoryEngine(heldResumes: .max))
        let engine = lifecycle(starts, patience: .milliseconds(50))
        _ = try await engine.connection()
        try await engine.suspend(grace: .zero)
        await #expect(throws: EngineHostFailure.running) { try await engine.resume() }
    }

    /// An engine that started in the background is suspended once started; a return to the front
    /// while that suspension is under way resumes it after, never before.
    @Test func aResumeWaitsForAStartUnderWay() async throws {
        let gate = SuspendGate()
        let starts = Starts(held: 0, engine: MemoryEngine(suspendGate: gate))
        let engine = lifecycle(starts)
        try await engine.suspend(grace: .zero)
        let connected = Task { try await engine.connection() }
        try await waitUntilAsync("the connection waiting at the gate") { await gate.waiters > 0 }
        let resumed = Task { try await engine.resume() }
        // The return to the front has begun (it is waiting for the start) before the suspension ends.
        try await waitUntilAsync("the resume under way") { await !engine.inBackground }
        await gate.release()
        _ = try await connected.value
        try await resumed.value
        #expect(!starts.engine.suspended)
    }
}
