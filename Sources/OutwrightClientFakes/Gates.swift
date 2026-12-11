// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A gate a fake waits at until the test opens it: what the fake does next comes when the test
/// says, never after a time. A wait is not ended by its task's cancellation, only by `open()`,
/// which the test calls in `defer`, so nothing waits past its test.
public final class TestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var came = 0

    public init() {}

    /// Whether the gate is open.
    public var isOpen: Bool { lock.withLock { opened } }

    /// How many waits have come to the gate, open or not.
    public var arrived: Int { lock.withLock { came } }

    /// Returns once the gate is open.
    public func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let goesOn = lock.withLock { () -> Bool in
                came += 1
                if opened { return true }
                waiting.append(continuation)
                return false
            }
            if goesOn { continuation.resume() }
        }
    }

    /// Opens the gate: every wait goes on, and every later one at once.
    public func open() {
        let letGo = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            opened = true
            defer { waiting = [] }
            return waiting
        }
        for continuation in letGo { continuation.resume() }
    }
}

/// How a task ended, once it has; throws `WaitRanOut` when it has not within `waitLimit` (the task
/// is then cancelled), so a test never waits for ever on work a broken product leaves hanging.
public func finished<Success: Sendable, Failure: Error>(
    _ task: Task<Success, Failure>, _ what: String = "", fileID: String = #fileID, line: Int = #line
) async throws -> Result<Success, Failure> {
    let outcome = Ended<Result<Success, Failure>>()
    let watching = Task { outcome.set(await task.result) }
    do {
        try await waitUntilAsync(what, fileID: fileID, line: line) { outcome.value != nil }
    } catch {
        task.cancel()
        watching.cancel()
        throw error
    }
    guard let ended = outcome.value else { throw WaitRanOut(what: what, fileID: fileID, line: line) }
    return ended
}

/// What a task ended with, set once from the task that waited for it.
private final class Ended<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var ended: Value?

    var value: Value? { lock.withLock { ended } }

    func set(_ value: Value) { lock.withLock { ended = value } }
}

/// Sleeps that end when the test says, so a product timer's waits are exact and fast: the product
/// takes `sleep` in place of `Task.sleep`.
@MainActor public final class ManualSleeps {
    private struct Sleeper {
        let id: Int
        let duration: Duration
        let wake: CheckedContinuation<Void, any Error>
    }

    private var asleep: [Sleeper] = []
    private var made = 0

    public init() {}

    public nonisolated var sleep: @Sendable (Duration) async throws -> Void {
        { duration in try await self.fallAsleep(duration) }
    }

    /// Sleeps until ended here; a sleep whose task is cancelled ends at once, throwing as
    /// `Task.sleep` does.
    private func fallAsleep(_ duration: Duration) async throws {
        made += 1
        let id = made
        try await withTaskCancellationHandler {
            try await self.wait(id, duration)
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    private func wait(_ id: Int, _ duration: Duration) async throws {
        try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
            if Task.isCancelled {
                wake.resume(throwing: CancellationError())
            } else {
                asleep.append(Sleeper(id: id, duration: duration, wake: wake))
            }
        }
    }

    private func cancel(_ id: Int) {
        guard let index = asleep.firstIndex(where: { $0.id == id }) else { return }
        asleep.remove(at: index).wake.resume(throwing: CancellationError())
    }

    /// How many sleeps began.
    public var started: Int { made }

    /// How many sleeps of `duration` are waiting.
    public func count(_ duration: Duration) -> Int { asleep.filter { $0.duration == duration }.count }

    /// Ends every sleep of `duration`; the test waits for what follows them.
    public func end(_ duration: Duration) {
        let ending = asleep.filter { $0.duration == duration }
        asleep.removeAll { $0.duration == duration }
        for sleep in ending { sleep.wake.resume() }
    }

    /// Ends the first sleep of `duration` that began; the test waits for what follows it.
    public func endOldest(_ duration: Duration) {
        guard let index = asleep.firstIndex(where: { $0.duration == duration }) else { return }
        asleep.remove(at: index).wake.resume()
    }

    /// Ends every sleep still waiting, as cancelled: for a test's `defer`, so no task sleeps past it.
    public func cancelAll() {
        let ending = asleep
        asleep = []
        for sleep in ending { sleep.wake.resume(throwing: CancellationError()) }
    }
}
