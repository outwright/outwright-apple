// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// The reading pane's subject, held header and body in one pass: the header its own height up to
/// half the place, the body the rest.
@Suite struct HeldLayoutTests {
    @Test func aShortHeaderKeepsItsHeightAndTheBodyTakesTheRest() {
        #expect(HeldLayout.heights(place: 800, needs: [40, 120, 1], holdsHeader: true) == [40, 120, 1, 639])
    }

    @Test func aTallHeaderTakesHalfThePlaceAndScrollsTheRest() {
        #expect(HeldLayout.heights(place: 600, needs: [40, 900, 1], holdsHeader: true) == [40, 300, 1, 259])
    }

    @Test func withoutAHeldHeaderTheMessagesTakeAllUnderTheSubject() {
        #expect(HeldLayout.heights(place: 600, needs: [40], holdsHeader: false) == [40, 560])
    }

    @Test func aPlaceTooSmallLeavesTheBodyNoneNeverLess() {
        #expect(HeldLayout.heights(place: 50, needs: [40, 30, 1], holdsHeader: true) == [40, 25, 1, 0])
        #expect(HeldLayout.heights(place: 600, needs: [.infinity, -5], holdsHeader: false) == [0, 0, 600])
    }
}
