// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import Testing

@testable import OutwrightUI

@MainActor @Suite struct FoldedFieldsTests {
    @Test func aRecipientWithAnEmptyNameShowsTheAddress() {
        let line = FoldedFields.names([
            MailAddress(name: "Bo", email: "bo@example.org"), MailAddress(name: "", email: "cia@example.org"),
        ])
        #expect(line == "Bo, cia@example.org")
    }
}
