// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// A request to open the event editor: a new event (on a day), or an event as one occurrence or the
/// whole series.
struct EventEditorRequest: Identifiable, Equatable {
    let id = UUID()
    var editing: EventRequest?
    /// A new all-day or timed event on this day, at the default time.
    var day: Date?
    /// A new event at this time (a slot tapped in the hour grid).
    var start: Date?
    var scope: EventScope = .event
    /// A new event typed so far elsewhere (the Mac's quick event), which the editor goes on with.
    var draft: EventEditorModel?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}
