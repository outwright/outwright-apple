// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import Testing

/// How long a test waits for what it expects before it fails: a hang guard, never what orders a
/// test. A minute, or `OUTWRIGHT_TEST_WAIT` (seconds, `5s` or `5`) when set, for the break checks
/// that prove a test still fails.
public let waitLimit: Duration = limit(from: ProcessInfo.processInfo.environment)

/// The pause between two looks at a state no observation reaches (a fake that is not `@Observable`):
/// the waiter sleeps so the work it waits for gets to run. Observed state wakes the waiter itself.
private let poll: Duration = .milliseconds(20)

func limit(from environment: [String: String]) -> Duration {
    guard var text = environment["OUTWRIGHT_TEST_WAIT"] else { return .seconds(60) }
    if text.hasSuffix("s") { text.removeLast() }
    guard let seconds = Double(text), seconds.isFinite, seconds > 0, seconds < 86_400 else { return .seconds(60) }
    return .milliseconds(Int(seconds * 1000))
}

/// A wait that ran out: the state it waited for never came. It names the line that waited.
public struct WaitRanOut: Error, CustomStringConvertible {
    public let what: String
    public let fileID: String
    public let line: Int

    public var description: String {
        let step = StepName.current.map { " in step \"\($0)\"" } ?? ""
        return "\(fileID):\(line)\(step): the wait ran out after \(waitLimit)\(what.isEmpty ? "" : ": \(what)")"
    }
}

/// Waits until `done` holds, and throws `WaitRanOut` when `waitLimit` passes first, so the test
/// stops there.
@MainActor
public func waitUntil(
    _ what: String = "", fileID: String = #fileID, line: Int = #line, _ done: () -> Bool
) async throws {
    try await waitUntil(limit: waitLimit, what, fileID: fileID, line: line, done)
}

@MainActor
func waitUntil(limit: Duration, _ what: String, fileID: String, line: Int, _ done: () -> Bool) async throws {
    let end = ContinuousClock.now + limit
    while true {
        var holds = false
        let change = Change()
        withObservationTracking { holds = done() } onChange: { change.fire() }
        if holds { return }
        guard ContinuousClock.now < end else { throw WaitRanOut(what: what, fileID: fileID, line: line) }
        try await change.wait(atMost: min(poll, end - ContinuousClock.now))
    }
}

/// One wake-up for a look at a state: from an observed change, or when `atMost` has passed (for
/// state nothing observes), whichever comes first.
private final class Change: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiter: CheckedContinuation<Void, Never>?

    func fire() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            fired = true
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume()
    }

    func wait(atMost span: Duration) async throws {
        let timer = Task { [self] in
            try await Task.sleep(for: span)
            fire()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let already = lock.withLock { () -> Bool in
                    if fired { return true }
                    waiter = continuation
                    return false
                }
                if already { continuation.resume() }
            }
        } onCancel: {
            fire()
        }
        timer.cancel()
        try Task.checkCancellation()
    }
}

/// Waits until `done` holds, on the caller's actor, and throws `WaitRanOut` when `waitLimit`
/// passes first.
public func waitUntilAsync(
    isolation: isolated (any Actor)? = #isolation, _ what: String = "", fileID: String = #fileID, line: Int = #line,
    _ done: () async -> Bool
) async throws {
    try await waitUntilAsync(isolation: isolation, limit: waitLimit, what, fileID: fileID, line: line, done)
}

func waitUntilAsync(
    isolation: isolated (any Actor)? = #isolation, limit: Duration, _ what: String, fileID: String, line: Int,
    _ done: () async -> Bool
) async throws {
    let end = ContinuousClock.now + limit
    while !(await done()) {
        guard ContinuousClock.now < end else { throw WaitRanOut(what: what, fileID: fileID, line: line) }
        try await Task.sleep(for: poll)
    }
}

/// Returns when the task is cancelled: a fake that never answers.
public func untilCancelled() async {
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    await withTaskCancellationHandler {
        for await _ in stream {}
    } onCancel: {
        continuation.finish()
    }
}

/// Fails the running test for a wait that ran out where nothing can throw (a gate, a held request):
/// the test fails at the waiting line, and does not hang.
func reportRanOut(_ ranOut: WaitRanOut) {
    Issue.record(Comment(rawValue: "\(ranOut)"))
}
