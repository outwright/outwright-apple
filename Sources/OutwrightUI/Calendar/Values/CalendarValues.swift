// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// TRANSP and the Microsoft busy status as the editor offers them; the engine's `show_as` words.
public enum ShowAs: String, Sendable, Equatable, Codable, CaseIterable { case busy, free, tentative, away }

/// An attendee's answer as the calendar views show it.
public enum Attendee {
    /// PARTSTAT.
    public enum Response: Sendable, Equatable, Codable { case needsAction, accepted, tentative, declined, delegated }
}

/// The colours a calendar can be given.
public enum CalendarPalette {
    public static let colors = [
        0x2F6FDB, 0xD9534F, 0x2E9E6B, 0xE08A1E, 0x8E5BD0, 0x1B9AAA, 0xC2478A, 0x7A8B3A
    ]
}
