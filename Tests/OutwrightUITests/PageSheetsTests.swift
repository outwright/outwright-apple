// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Testing

@testable import OutwrightUI

/// A page asked for over a screen whose pages open as sheets: a window shows one sheet at a time.
@MainActor @Suite struct PageSheetsTests {
    @Test func aPageAskedForWithNoSheetOpenOpensAtOnce() {
        let sheets = PageSheets()
        var opened = false
        sheets.closeAll { opened = true }
        #expect(opened)
    }

    @Test func aPageAskedForWhileASheetIsOpenOpensOnceItHasClosed() {
        let sheets = PageSheets()
        sheets.opened()
        let asked = sheets.closing
        var opened = false
        sheets.closeAll { opened = true }
        // The open sheet is asked to close, and the page waits for it.
        #expect(sheets.closing != asked)
        #expect(!opened)
        sheets.closed()
        #expect(opened)
    }

    @Test func aPageWaitsForEverySheetOpen() {
        let sheets = PageSheets()
        sheets.opened()
        sheets.opened()
        var opened = 0
        sheets.closeAll { opened += 1 }
        sheets.closed()
        #expect(opened == 0)
        sheets.closed()
        #expect(opened == 1)
        // A sheet closing later does not open it again.
        sheets.closed()
        #expect(opened == 1)
    }
}
