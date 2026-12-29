// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

internal import Synchronization

/// Whether Outwright may notify, as the phone's notifier asks it when the engine hands a reminder
/// over: once a process, only while the owner was never asked, and without waiting for the answer,
/// so a question left open never holds the engine's command that handed them. The system refuses
/// reminders until the owner allows them; the app hands them over again once allowed
/// (`NotificationsModel.cameToFront`). The system's side is given, so it is tested.
public final class NotificationPermission: Sendable {
    private let readStatus: @Sendable (@escaping @Sendable (Bool) -> Void) -> Void
    private let ask: @Sendable (@escaping @Sendable (Bool) -> Void) -> Void
    private let asked = Mutex(false)
    private let granted = Mutex<(@Sendable () -> Void)?>(nil)

    /// `readStatus` reads the system's settings and answers, whenever it has them, whether the
    /// owner was never asked; `ask` puts the question and returns without waiting for its answer,
    /// which it gives later (true for allowed).
    public init(
        readStatus: @escaping @Sendable (@escaping @Sendable (Bool) -> Void) -> Void,
        ask: @escaping @Sendable (@escaping @Sendable (Bool) -> Void) -> Void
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
        readStatus { [self] notDetermined in
            guard notDetermined else { return }
            ask { allowed in
                if allowed, let act = self.granted.withLock({ $0 }) { act() }
            }
        }
    }

    /// What is done when the owner allows notifications in answer to the question: the reminders
    /// handed over while it was open were refused (#322).
    public func whenGranted(_ act: @escaping @Sendable () -> Void) {
        granted.withLock { $0 = act }
    }
}
