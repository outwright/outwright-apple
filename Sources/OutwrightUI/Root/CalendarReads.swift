// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// What the calendar's screens read on: they read again whenever it moves.
public struct CalendarReads: Hashable, Sendable {
    /// The engine answers, is not suspended and knows the phone's zone.
    public var ready: Bool
    /// The times it answered again (its start, each resume).
    public var answers: Int
    /// The accounts, which bring their calendars.
    public var accounts: [String]
    /// The engine's `calendar` broadcasts.
    public var changes: Int
}

extension AppModel {
    /// Keeps `calendarReads`, what the Calendar tab and an event's details read on: the engine
    /// answering (at launch, it does not yet), each return to the front, the accounts and each
    /// calendar broadcast.
    func keepCalendarReads() {
        let reads = CalendarReads(
            ready: engineStatus == .ready && !engineSuspended && engineKnowsZone, answers: engineAnswers,
            accounts: engineAccounts.map(\.id), changes: calendarChanges)
        if reads != calendarReads { calendarReads = reads }
    }
}
