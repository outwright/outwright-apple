// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

extension EventEditorModel {
    /// The days the event covers, as its own zone has them (the phone's for a UTC time): 08:00 on
    /// the 11th in Auckland is the 11th, whatever day it is on the phone then.
    func makeAllDay() {
        let first = EditorTimes.day(shownWall(details.start))
        let endWall = shownWall(details.end)
        var last = EditorTimes.day(endWall)
        let pastMidnight = (endWall.hour ?? 0) != 0 || (endWall.minute ?? 0) != 0 || (endWall.second ?? 0) != 0
        if last <= first || pastMidnight { last = EditorTimes.utc.date(byAdding: .day, value: 1, to: last) ?? last }
        timedHours = (details.start, details.end)
        details.start = EditorTimes.make(like: .date(year: 1, month: 1, day: 1), at: first, phone: EditorTimes.utc)
        details.end = EditorTimes.make(
            like: .date(year: 1, month: 1, day: 1), at: max(last, first), phone: EditorTimes.utc)
    }

    /// The wall clock a time shows in the editor: its own for a day, a floating or a zoned time, the
    /// phone's for a UTC one.
    private func shownWall(_ time: EventTime) -> DateComponents {
        guard case .utc(let date) = time else { return EditorTimes.wall(time) }
        return ProlepticClock.wall(of: date, in: phone.timeZone) ?? EditorTimes.wall(time)
    }
}
