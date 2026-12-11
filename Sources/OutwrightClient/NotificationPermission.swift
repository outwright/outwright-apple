// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

internal import Synchronization

/// Whether Outwright may notify, as the phone's notifier asks it when the engine hands a reminder
/// over: once a process, only while the owner was never asked, and without waiting for the answer.
/// The reminders go over either way (the system shows them once allowed), and a question left open
/// never holds the engine's command that handed them. The system's side is given, so it is tested.
public final class NotificationPermission: Sendable {
    private let readStatus: @Sendable (@escaping @Sendable (Bool) -> Void) -> Void
    private let ask: @Sendable () -> Void
    private let asked = Mutex(false)

    /// `readStatus` reads the system's settings and answers, whenever it has them, whether the
    /// owner was never asked; `ask` puts the question and returns without waiting for its answer.
    public init(
        readStatus: @escaping @Sendable (@escaping @Sendable (Bool) -> Void) -> Void,
        ask: @escaping @Sendable () -> Void
    ) {
        self.readStatus = readStatus
        self.ask = ask
    }

    /// Asks the owner, the first time in this process only and only while never asked before;
    /// returns at once.
    public func askOnce() {
        let first = asked.withLock { asked in
            defer { asked = true }
            return !asked
        }
        guard first else { return }
        let ask = self.ask
        readStatus { notDetermined in
            if notDetermined { ask() }
        }
    }
}
