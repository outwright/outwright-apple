// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The time the answer limit is counted in: the system's, or a test's that moves only as the test
/// says.
struct AnswerClock: Sendable {
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    /// Sleeps until the instant; returns early once the task is cancelled.
    var sleep: @Sendable (_ until: ContinuousClock.Instant) async -> Void = {
        try? await Task.sleep(until: $0, clock: .continuous)
    }
}

/// The limit on the engine's silence (#240): the engine says on a running command's session every
/// 10 s that it is at work on it (an `alive` event), however long the work takes; a call whose
/// session has heard nothing for the client's `answerLimit` ends as not answered, so no screen
/// waits for ever on an engine that stopped.
extension EngineClient {
    /// The limit: three of the engine's alive events missed.
    static let defaultAnswerLimit: Duration = .seconds(30)

    /// A sleep that ends this much later than it was due was a process frozen or a device asleep,
    /// not an engine silent: the clock starts again.
    static let frozenGap: Duration = .seconds(2)

    /// While paused, no call is given up (the engine is suspended and parks the calls until the
    /// return); unpaused, the engine's silence is counted from now.
    public func pauseAnswers(_ paused: Bool) {
        answersPaused = paused
        guard !paused else { return }
        let now = clock.now()
        for session in lastHeard.keys { lastHeard[session] = now }
    }

    /// Ends the session's call as not answered once the engine has said nothing on it for `limit`
    /// while no question to the owner is open, and cancels the command. Time the app was frozen or
    /// the device asleep does not count.
    func watch(session: String, prompt: Int, limit: Duration) async {
        while !Task.isCancelled, sessions[session] != nil {
            let now = clock.now()
            let heard = lastHeard[session] ?? now
            if (asking[session] ?? 0) == 0, !answersPaused, now - heard >= limit {
                fail(prompt, .notAnswered)
                await cancel(session: session)
                return
            }
            if (asking[session] ?? 0) > 0 || answersPaused { lastHeard[session] = now }
            let due = now + min(limit, max(.milliseconds(10), heard + limit - now))
            await clock.sleep(due)
            let woke = clock.now()
            if woke - due > Self.frozenGap, sessions[session] != nil { lastHeard[session] = woke }
        }
    }

    /// Ends a request with no reply within `limit` as not answered. A sleep that ends late (the app
    /// frozen, the device asleep) starts the limit again, as `watch` does.
    func limitReply(_ id: Int, within limit: Duration) {
        let clock = clock
        limitTimers[id] = Task {
            var due = clock.now() + limit
            while !Task.isCancelled {
                await clock.sleep(due)
                guard !Task.isCancelled else { return }
                guard let later = Self.limit(due: due, wokeAt: clock.now(), limit: limit) else {
                    self.fail(id, .notAnswered)
                    return
                }
                due = later
            }
        }
    }

    /// A limit due at `due`, its sleep ended at `woke`: nil when it is up, or when it is due again,
    /// `limit` from waking, because the sleep ended too late to count (the app frozen or the device
    /// asleep).
    static func limit(
        due: ContinuousClock.Instant, wokeAt woke: ContinuousClock.Instant, limit: Duration
    ) -> ContinuousClock.Instant? {
        woke - due > frozenGap ? woke + limit : nil
    }
}
