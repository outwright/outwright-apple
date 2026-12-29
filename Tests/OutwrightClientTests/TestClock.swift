// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

@testable import OutwrightClient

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
