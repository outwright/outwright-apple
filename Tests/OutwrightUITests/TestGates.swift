// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClientFakes
import Testing

/// A sleep a test ends: whatever waits in it stays until `release`, so a test drives what comes
/// meanwhile with no clock and no dependence on the machine's speed. A sleep the test forgot to
/// release goes on when `waitLimit` has passed, with the failure recorded: the test fails and
/// does not hang.
@MainActor final class SleepGate {
    private var sleepers: [Int: CheckedContinuation<Void, Never>] = [:]
    private var came = 0
    private var isOpen = false

    /// The sleep to hand the model under test.
    nonisolated var sleep: @Sendable (Duration) async throws -> Void {
        { [self] _ in await self.park() }
    }

    private func park() async {
        guard !isOpen else { return }
        came += 1
        let id = came
        await withCheckedContinuation { continuation in
            sleepers[id] = continuation
            Task { [weak self] in
                // swiftlint:disable:next no_test_clock - the hang guard, at waitLimit, never what orders a test
                try? await Task.sleep(for: waitLimit)
                guard let self, let late = self.sleepers.removeValue(forKey: id) else { return }
                Issue.record("a sleep in the gate was never released: the wait ran out after \(waitLimit)")
                late.resume()
            }
        }
    }

    /// Answers once something sleeps in the gate.
    func parked(fileID: String = #fileID, line: Int = #line) async throws {
        try await waitUntil("something sleeps in the gate", fileID: fileID, line: line) { isParked }
    }

    /// Whether something sleeps in the gate now.
    var isParked: Bool { !sleepers.isEmpty }

    /// Ends every sleep under way.
    func release() {
        let waking = sleepers
        sleepers = [:]
        for sleeper in waking.values { sleeper.resume() }
    }

    /// Ends every sleep under way and lets each one to come through: for the end of a test, where
    /// what it started may still come to sleep.
    func open() {
        isOpen = true
        release()
    }
}
