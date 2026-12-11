// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Observation

/// A sleep a test ends: whatever waits in it stays until `release`, so a test drives what comes
/// meanwhile with no clock and no dependence on the machine's speed.
@MainActor final class SleepGate {
    private var sleepers: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    /// The sleep to hand the model under test.
    nonisolated var sleep: @Sendable (Duration) async throws -> Void {
        { [self] _ in await self.park() }
    }

    private func park() async {
        await withCheckedContinuation { continuation in
            sleepers.append(continuation)
            let waiting = watchers
            watchers = []
            for watcher in waiting { watcher.resume() }
        }
    }

    /// Answers once something sleeps in the gate.
    func parked() async {
        guard sleepers.isEmpty else { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    /// Whether something sleeps in the gate now.
    var isParked: Bool { !sleepers.isEmpty }

    /// Ends every sleep under way.
    func release() {
        let waking = sleepers
        sleepers = []
        for sleeper in waking { sleeper.resume() }
    }
}

/// Answers once `done` holds, looking again only when what it reads (observed state) changes: no
/// polling and no clock.
@MainActor
func whenTrue(_ done: @escaping @MainActor () -> Bool) async {
    while !done() {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            withObservationTracking {
                _ = done()
            } onChange: {
                continuation.resume()
            }
        }
    }
}
