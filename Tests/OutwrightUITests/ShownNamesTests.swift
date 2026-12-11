// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// Names a sender chose (their name, the subject, an attachment's name) are shown without the
/// characters that turn the text around them, so "invoice‮fdp.exe" cannot pass for a PDF.
@MainActor @Suite struct ShownNamesTests {
    private static let steering = ["\u{202E}", "\u{202D}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{2066}",
                                   "\u{2067}", "\u{2068}", "\u{2069}", "\u{200E}", "\u{200F}", "\u{061C}"]

    private func steers(_ text: String) -> Bool {
        Self.steering.contains { text.contains($0) }
    }

    @Test func testBidiControlsStrippedFromNames() {
        let turned = "Invoice \u{202E}fdp.exe\u{2066}"
        let row = MailRow(
            id: "m1", thread: "t1", account: "a1", folder: "inbox", date: Date(timeIntervalSince1970: 1_800_000_000),
            from: MailAddress(name: turned, email: "bo@example.org"), subject: turned)
        #expect(!steers(row.senderName))
        #expect(row.senderName.contains("Invoice"))
        #expect(!steers(row.shownSubject))
        #expect(row.shownSubject.contains("fdp.exe"))
        let part = MailPart(index: 0, name: "photo\u{202E}gnp.exe", type: "image/png", size: 8, contentID: nil)
        #expect(part.shownName == "photognp.exe")
        #expect(AttachmentFiles.safeName("photo\u{202E}gnp.exe") == "photognp.exe")
        for control in Self.steering {
            #expect(!steers(AttachmentFiles.safeName("a\(control)b.pdf")))
        }
    }

    /// The link sheet names where the link goes on a line of its own, however long the address:
    /// the host, never a name put before it.
    @Test func testLinkSheetShowsTheHost() throws {
        let long = try #require(URL(string: "https://evil.example/" + String(repeating: "www.bank.example/", count: 400)))
        #expect(LinkConfirmation.host(of: long) == "evil.example")
        let posing = try #require(URL(string: "https://www.bank.example:443@evil.example/login"))
        #expect(LinkConfirmation.host(of: posing) == "evil.example")
        #expect(LinkConfirmation.host(of: try #require(URL(string: "mailto:bo@example.org"))) == nil)
    }

    /// A chip shows the address when the name the sender gave is itself an address, so a name of
    /// "ceo@example.org" on another address is never taken for it.
    @Test func testChipShowsAddressWhenNameIsAnAddress() {
        let posing = MailAddress(name: "ceo@example.org", email: "x@attacker.example")
        #expect(posing.chipText == "x@attacker.example")
        #expect(FoldedFields.names([posing]) == "x@attacker.example")
        let named = MailAddress(name: "Bo Ek", email: "bo@example.org")
        #expect(named.chipText == "Bo Ek")
        #expect(FoldedFields.names([named]) == "Bo Ek")
        let blank = MailAddress(name: "", email: "bo@example.org")
        #expect(blank.chipText == "bo@example.org")
    }
}
