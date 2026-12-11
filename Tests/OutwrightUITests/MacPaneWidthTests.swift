// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import Foundation
import Testing

@testable import OutwrightUI

/// Dragging a side pane's edge (the Today pane, an event's details): it widens and narrows within its
/// bounds, and the Today pane dragged well past its narrowest closes, as Outlook's does.
@Suite struct MacPaneWidthTests {
    private let today = MacPaneBounds.today

    @Test func draggingLeftWidensThePane() {
        #expect(today.dragged(from: 260, by: -40) == .width(300))
    }

    @Test func draggingRightNarrowsThePane() {
        #expect(today.dragged(from: 260, by: 30) == .width(230))
    }

    @Test func thePaneNeverGrowsPastItsWidest() {
        #expect(today.dragged(from: 300, by: -500) == .width(today.widest))
    }

    @Test func aLittlePastTheNarrowestThePaneStaysAtTheNarrowest() {
        let width = today.narrowest - 10
        #expect(today.dragged(from: 260, by: 260 - width) == .width(today.narrowest))
    }

    @Test func wellPastTheNarrowestTheTodayPaneCloses() {
        #expect(today.dragged(from: 260, by: 200) == .close)
    }

    @Test func anEventsDetailsNeverCloseByDragging() {
        let event = MacPaneBounds.event
        #expect(event.dragged(from: event.standard, by: 1_000) == .width(event.narrowest))
    }

    @Test func aSavedWidthOutOfBoundsIsBroughtBackInside() {
        #expect(today.shown(10) == today.narrowest)
        #expect(today.shown(.infinity) == today.widest)
        #expect(today.shown(.nan) == today.standard)
    }
}
#endif
