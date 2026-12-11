// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// A spinner only for a wait that lasts: none before the delay, then shown at least the minimum.
/// Each ended sleep is followed by a wait for the flag's task that slept, so what follows it has run.
@MainActor @Suite struct DelayedFlagTests {
    private let delay = Duration.milliseconds(250)
    private let minimum = Duration.milliseconds(400)

    private func flag(_ sleeps: ManualSleeps) -> DelayedFlag {
        DelayedFlag(delay: delay, minimum: minimum, sleep: sleeps.sleep)
    }

    /// Ends the sleeps of `duration` and waits for the flag's sleeping task to have run on.
    private func end(_ duration: Duration, of sleeps: ManualSleeps, _ sleeping: Task<Void, Never>?) async {
        sleeps.end(duration)
        await sleeping?.value
    }

    @Test func aWaitShorterThanTheDelayNeverShows() async throws {
        let sleeps = ManualSleeps()
        let flag = flag(sleeps)
        flag.set(true)
        try await waitUntil { sleeps.count(delay) == 1 }
        #expect(!flag.isShown)
        let delaying = flag.timer
        flag.set(false)
        await end(delay, of: sleeps, delaying)
        #expect(!flag.isShown)
    }

    @Test func aLongerWaitShowsAfterTheDelay() async throws {
        let sleeps = ManualSleeps()
        let flag = flag(sleeps)
        flag.set(true)
        try await waitUntil { sleeps.count(delay) == 1 }
        #expect(!flag.isShown)
        await end(delay, of: sleeps, flag.timer)
        #expect(flag.isShown)
    }

    @Test func aShownSpinnerStaysAtLeastTheMinimum() async throws {
        let sleeps = ManualSleeps()
        let flag = flag(sleeps)
        flag.set(true)
        try await waitUntil { sleeps.count(delay) == 1 }
        await end(delay, of: sleeps, flag.timer)
        #expect(flag.isShown)
        flag.set(false)
        #expect(flag.isShown, "the wait ended before the minimum")
        try await waitUntil { sleeps.count(minimum) == 1 }
        await end(minimum, of: sleeps, flag.timer)
        #expect(!flag.isShown)
    }

    @Test func aWaitEndingAfterTheMinimumHidesAtOnce() async throws {
        let sleeps = ManualSleeps()
        let flag = flag(sleeps)
        flag.set(true)
        try await waitUntil { sleeps.count(delay) == 1 }
        await end(delay, of: sleeps, flag.timer)
        try await waitUntil { sleeps.count(minimum) == 1 }
        await end(minimum, of: sleeps, flag.timer)
        #expect(flag.isShown, "still waiting")
        flag.set(false)
        #expect(!flag.isShown)
    }

    @Test func aRestartedWaitStartsTheDelayAgain() async throws {
        let sleeps = ManualSleeps()
        let flag = flag(sleeps)
        flag.set(true)
        try await waitUntil { sleeps.count(delay) == 1 }
        flag.set(false)
        flag.set(true)
        // The earlier wait's delay is cancelled; the new one runs from the start.
        try await waitUntil { sleeps.started == 2 && sleeps.count(delay) == 1 }
        #expect(sleeps.started == 2)
        #expect(sleeps.count(delay) == 1)
        #expect(!flag.isShown)
        await end(delay, of: sleeps, flag.timer)
        #expect(flag.isShown)
    }

    @Test func aWaitAgainWhileShownKeepsItShown() async throws {
        let sleeps = ManualSleeps()
        let flag = flag(sleeps)
        flag.set(true)
        try await waitUntil { sleeps.count(delay) == 1 }
        await end(delay, of: sleeps, flag.timer)
        flag.set(false)
        flag.set(true)
        try await waitUntil { sleeps.count(minimum) == 1 }
        await end(minimum, of: sleeps, flag.timer)
        #expect(flag.isShown)
    }

    /// A cancelled sleep of the test's own ends, so no task is left waiting on it.
    @Test func aCancelledSleepEnds() async throws {
        let sleeps = ManualSleeps()
        let sleeping = Task { try await sleeps.sleep(.seconds(1)) }
        try await waitUntil { sleeps.count(.seconds(1)) == 1 }
        sleeping.cancel()
        let ended = await sleeping.result
        #expect(throws: CancellationError.self) { try ended.get() }
        #expect(sleeps.count(.seconds(1)) == 0)
    }
}
