// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// The instant an edit time names: in its zone, by its IANA id; on the phone's clock otherwise.
@Suite struct EventTimeTests {
    /// A time in a zone is placed in that zone; one in a zone the system does not know follows the phone.
    @Test func zonedTimesArePlacedInTheirZone() {
        let berlin = EventTime.zoned(Cal.wall(2026, 7, 1, 9), zone: "Europe/Berlin")
        #expect(berlin.instant(in: .gmt) == Cal.instant(2026, 7, 1, 7, in: .gmt))
        let unknown = EventTime.zoned(Cal.wall(2026, 7, 1, 9), zone: "Nowhere/Atlantis")
        #expect(unknown.instant(in: Cal.stockholm) == Cal.instant(2026, 7, 1, 9))
    }

    /// A wall time in the spring gap moves forward by the gap; one in the repeated hour takes the first.
    @Test func gapsMoveForwardAndRepeatsTakeTheFirst() {
        let gap = EventTime.zoned(Cal.wall(2026, 3, 29, 2, 30), zone: "Europe/Stockholm")
        #expect(gap.instant(in: .gmt) == Cal.instant(2026, 3, 29, 1, 30, in: .gmt))
        let repeated = EventTime.zoned(Cal.wall(2026, 10, 25, 2, 30), zone: "Europe/Stockholm")
        #expect(repeated.instant(in: .gmt) == Cal.instant(2026, 10, 25, 0, 30, in: .gmt))
    }

    /// A day that is no date, or a year out of range, names no instant.
    @Test func aTimeThatIsNoDateIsNone() {
        #expect(EventTime.date(year: 2026, month: 2, day: 30).instant(in: .gmt) == nil)
        #expect(EventTime.floating(Cal.wall(10_000, 1, 1, 9)).instant(in: .gmt) == nil)
        #expect(EventTime.date(year: 2028, month: 2, day: 29).instant(in: .gmt) != nil)
    }

    /// Before 1582 the calendar is still Gregorian, as the engine counts it: no switch to Julian.
    @Test @MainActor func earlyYearsAreProlepticGregorian() {
        let early = Date(timeIntervalSince1970: -14_826_639_600)  // 1500-03-01 09:00 UTC, proleptic
        #expect(EventTime.floating(Cal.wall(1500, 3, 1, 9)).instant(in: .gmt) == early)
        #expect(EventTime.zoned(Cal.wall(1500, 3, 1, 9), zone: "UTC").instant(in: Cal.stockholm) == early)
        #expect(EditorTimes.wall(.utc(early)) == Cal.wall(1500, 3, 1, 9))
        // 1500 is no leap year: the day after an all-day event's last day, 28 February, is 1 March.
        #expect(
            EventEditorModel.time(.day(year: 1500, month: 2, day: 28), allDayEnd: true)
                == .date(year: 1500, month: 3, day: 1))
    }
}
