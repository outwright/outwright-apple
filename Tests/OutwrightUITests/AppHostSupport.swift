// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightHandover
import Synchronization

@testable import OutwrightUI

/// An engine the lifecycle starts, suspends and resumes, as a test tells it to.
final class MemoryEngine: StartedEngine {
    private struct State {
        var suspended = false
        var resumes = 0
        var heldResumes = 0
        var closed = false
        var interrupted = false
    }

    private let state = Mutex(State())
    private let suspendGate: TestGate?
    private let clock: JumpClock?

    /// The pipe it hands out, when a test ends it itself; else a new one each time.
    private let pipe: ScriptedEngine?

    init(heldResumes: Int = 0, suspendGate: TestGate? = nil, clock: JumpClock? = nil, pipe: ScriptedEngine? = nil) {
        self.pipe = pipe
        state.withLock { $0.heldResumes = heldResumes }
        self.suspendGate = suspendGate
        self.clock = clock
    }

    var suspended: Bool { state.withLock { $0.suspended } }
    var resumes: Int { state.withLock { $0.resumes } }
    var closed: Bool { state.withLock { $0.closed } }
    var interrupted: Bool { state.withLock { $0.interrupted } }

    func connection() throws(EngineHostFailure) -> any EngineConnection { pipe ?? ScriptedEngine() }

    func suspend(grace: Duration) async throws(EngineHostFailure) {
        await suspendGate?.wait()
        state.withLock { $0.suspended = true }
    }

    func resume() async throws(EngineHostFailure) {
        clock?.advance(by: .milliseconds(10))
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
    func interrupt() { state.withLock { $0.interrupted = true } }
    func close() { state.withLock { $0.closed = true } }
}

/// A clock only the test moves.
final class JumpClock: Sendable {
    // swiftlint:disable:next no_test_clock - a clock the test moves by hand starts from a real instant
    private let start = ContinuousClock.now
    private let moved = Mutex(Duration.zero)

    func advance(by time: Duration) { moved.withLock { $0 += time } }

    var lifecycle: LifecycleClock {
        LifecycleClock(now: { self.start.advanced(by: self.moved.withLock { $0 }) }, expire: nil)
    }
}

/// Starts of an engine, the first `held` of them refused as the home being held elsewhere.
final class Starts: Sendable {
    private let count = Mutex(0)
    private let held: Int
    let engine: MemoryEngine
    let clock: JumpClock
    private let takes: Duration

    init(held: Int, engine: MemoryEngine = MemoryEngine(), takes: Duration = .zero, clock: JumpClock = JumpClock()) {
        self.clock = clock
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

/// The asks for the home another process holds, and the release that answers them.
final class Asks: HomeRequests {
    private let wants = Mutex(0)
    private let lets = Mutex(0)
    private let watchers = Mutex<[Int: @Sendable () -> Void]>([:])
    private let next = Mutex(0)
    private let releasesAtOnce: Bool

    init(releasesAtOnce: Bool = true) { self.releasesAtOnce = releasesAtOnce }

    var made: Int { wants.withLock { $0 } }
    var letGoCount: Int { lets.withLock { $0 } }

    func want() {
        wants.withLock { $0 += 1 }
        if releasesAtOnce { released() }
    }

    func letGo() { lets.withLock { $0 += 1 } }
    func isWanted() -> Bool { false }
    func watch(_ asked: @escaping @Sendable () -> Void) -> any HomeRequestWatch { Ended {} }

    func released() {
        for done in watchers.withLock({ Array($0.values) }) { done() }
    }

    func watchReleased(_ done: @escaping @Sendable () -> Void) -> any HomeRequestWatch {
        let key = next.withLock { next in
            next += 1
            return next
        }
        watchers.withLock { $0[key] = done }
        return Ended { self.watchers.withLock { _ = $0.removeValue(forKey: key) } }
    }

    private struct Ended: HomeRequestWatch {
        let ending: @Sendable () -> Void
        func end() { ending() }
    }
}

func lifecycle(
    _ starts: Starts, patience: Duration = .seconds(5), asks: Asks = Asks(),
    once: @escaping EngineLifecycle.Opening = { .failure(EngineHostFailure(reason: "no one-shot")) }
) -> EngineLifecycle {
    EngineLifecycle(start: { starts.start() }, once: once, patience: patience, clock: starts.clock.lifecycle, home: asks)
}

/// Starts fake daemons on one home.
actor DaemonStarter {
    let home: URL
    private(set) var starts = 0
    private(set) var daemons: [FakeDaemon] = []

    init(home: URL) { self.home = home }

    func start() throws(EngineHostFailure) {
        starts += 1
        do {
            daemons.append(try FakeDaemon(home: home))
        } catch {
            throw EngineHostFailure(reason: "no socket")
        }
    }

    nonisolated var launch: @Sendable () async throws(EngineHostFailure) -> Void {
        { () async throws(EngineHostFailure) in try await self.start() }
    }

    func stopAll() {
        for daemon in daemons { daemon.stop() }
    }
}

/// A reader of the old setup that counts its reads.
final class CountingReader: OldSetupReading, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    var count: Int { lock.withLock { reads } }

    func readOldSetup() throws(HandoverError) -> OldSetup? {
        lock.withLock { reads += 1 }
        return nil
    }

    func removeOldSetup() throws(HandoverError) {}
}

@objc(OutwrightTestHooks)
@MainActor
final class TestHooks: NSObject, LaunchHooks {
    var clockOffset: TimeInterval { 90 }
}

@objc(OutwrightCountingSampleHooks)
@MainActor
final class CountingSampleHooks: NSObject, LaunchHooks {
    static var made = 0

    func sampleModel() -> AppModel? {
        Self.made += 1
        return AppModel()
    }
}
