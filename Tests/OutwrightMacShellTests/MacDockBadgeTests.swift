// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Testing

@testable import OutwrightMacShell

/// The Dock icon's unread number, set on the Dock tile (no notification permission needed).
@Suite struct MacDockBadgeTests {
    @Test func theNumberIsShownAndNoneIsNothing() {
        #expect(MacDockBadge.label(for: 7) == "7")
        #expect(MacDockBadge.label(for: 0) == nil)
        #expect(MacDockBadge.label(for: -3) == nil)
    }

    @Test func aLargeNumberIsCapped() {
        #expect(MacDockBadge.label(for: 12_345) == "9999+")
    }
}
