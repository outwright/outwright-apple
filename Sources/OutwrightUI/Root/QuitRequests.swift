// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// The Mac's requests to quit, each answered exactly once: by its own commit of what is pending or by
/// its own timer, whichever comes first. A later request overtakes an earlier one, so a late answer
/// for the earlier (its timer firing) never answers the later before its own commit. An answer that
/// quits makes the app ready to terminate; one that stays (a sheet stayed open, the owner cancelled
/// over unsaved work) does not. A terminate the system refused makes it not ready again, so the next
/// Quit commits again rather than terminating at once.
///
/// A quit event (a log out, a restart, the Dock's Quit) waits for its answer: it is answered with the
/// decision of the request it came with, or of the request that overtook it, once, never before.
public struct QuitRequests: Sendable {
    /// The latest request.
    private var latest = 0
    /// Whether the latest request has been answered.
    private var answered = true
    /// The quit events waiting for an answer, in the order they came.
    public private(set) var unansweredEvents: [Int] = []
    /// What was pending has been committed (or waited for long enough): the app may terminate.
    public private(set) var isReady = false

    public init() {}

    /// A new request, with the quit event that asked for it, if one did; what answers it passes the
    /// number back to `answer`.
    public mutating func begin(event: Int? = nil) -> Int {
        latest = latest &+ 1
        answered = false
        isReady = false
        if let event { unansweredEvents.append(event) }
        return latest
    }

    /// The answer to `request` now: only the latest request, and only once; nil for any other. It
    /// quits unless `staying`, and answers every quit event still waiting the same way.
    public mutating func answer(_ request: Int, staying: Bool = false) -> QuitAnswer? {
        guard request == latest, !answered else { return nil }
        answered = true
        isReady = !staying
        let events = unansweredEvents
        unansweredEvents = []
        return QuitAnswer(quits: !staying, events: events)
    }

    /// A quit event for the request open now (one that is being decided): answered with it, or with
    /// the next request when none is open.
    public mutating func join(event: Int) {
        unansweredEvents.append(event)
    }

    /// The app was asked to terminate and is still running: the system refused.
    public mutating func terminateRefused() {
        isReady = false
    }
}

/// How a quit request was answered: whether the app terminates, and the quit events to answer so.
public struct QuitAnswer: Sendable, Equatable {
    public let quits: Bool
    public let events: [Int]

    public init(quits: Bool, events: [Int]) {
        self.quits = quits
        self.events = events
    }
}
