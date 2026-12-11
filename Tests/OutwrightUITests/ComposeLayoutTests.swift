// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI
import Testing

@testable import OutwrightUI

@Suite struct ComposeLayoutTests {
    @Test func onAPhoneOnItsSideTheToolbarGoesIntoTheHeader() {
        #expect(ComposeLayout.of(height: .compact) == .toolbarInHeader)
    }

    @Test func otherwiseTheToolbarStaysOverTheKeyboard() {
        #expect(ComposeLayout.of(height: .regular) == .toolbarBelow)
        #expect(ComposeLayout.of(height: nil) == .toolbarBelow)
    }

    /// On its side, the recipients and subject fold into one line exactly while the text has the
    /// keyboard: the e2e test reads that the text has it from the folded line.
    @Test func onItsSideTheFieldsFoldWhileTheTextHasTheKeyboard() {
        #expect(ComposeLayout.foldsFields(height: .compact, writing: true, unfolded: false))
        #expect(!ComposeLayout.foldsFields(height: .compact, writing: false, unfolded: false))
    }

    /// Tapped open, the fields stay open; upright, or with no size class yet, they never fold.
    @Test func unfoldedOrUprightTheFieldsShow() {
        #expect(!ComposeLayout.foldsFields(height: .compact, writing: true, unfolded: true))
        #expect(!ComposeLayout.foldsFields(height: .regular, writing: true, unfolded: false))
        #expect(!ComposeLayout.foldsFields(height: nil, writing: true, unfolded: false))
    }
}
