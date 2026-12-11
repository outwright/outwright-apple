// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// What compose makes of text typed and not yet turned into recipients, and of a link typed in the
/// toolbar.
@MainActor @Suite struct ComposeTypingTests {
    @Test func typedAddressesAreEnoughToSend() {
        var typed = TypedRecipients()
        #expect(!typed.canSend(hasRecipients: false))
        #expect(typed.canSend(hasRecipients: true))
        typed[.to] = "not an address"
        #expect(!typed.canSend(hasRecipients: false))
        typed[.bcc] = "Bo Ek <bo@example.org>, cy@example.org"
        #expect(typed.canSend(hasRecipients: false))
        #expect(typed.addresses.map(\.email) == ["bo@example.org", "cy@example.org"])
    }

    @Test func suggestionsAreForTheRecipientLineInFocus() {
        var typed = TypedRecipients()
        typed[.cc] = "  bo "
        #expect(typed.query(in: .cc) == "bo")
        #expect(typed.query(in: .to) == nil)
        #expect(typed.query(in: .subject) == nil)
        #expect(typed.query(in: nil) == nil)
        typed[.cc] = "   "
        #expect(typed.query(in: .cc) == nil)
    }

    @Test func eachLineGoesWithTheSendAsTyped() {
        var typed = TypedRecipients()
        typed[.to] = "bo@example.org"
        typed[.cc] = ""
        typed[.subject] = "Hej"
        #expect(typed.recipientLines == [.to: "bo@example.org", .cc: ""])
    }

    /// A web address as typed ("example.org" taken as https), or a mail address; nothing else.
    @Test func aLinkIsAWebOrMailAddress() {
        #expect(ComposeToolbar.linkURL(" example.org/path ")?.absoluteString == "https://example.org/path")
        #expect(ComposeToolbar.linkURL("http://example.org")?.absoluteString == "http://example.org")
        #expect(ComposeToolbar.linkURL("MAILTO:bo@example.org")?.absoluteString == "MAILTO:bo@example.org")
        #expect(ComposeToolbar.linkURL("mailto:not an address") == nil)
        #expect(ComposeToolbar.linkURL("localhost") == nil)
        #expect(ComposeToolbar.linkURL("javascript://alert(1)") == nil)
        #expect(ComposeToolbar.linkURL("ftp://example.org") == nil)
        #expect(ComposeToolbar.linkURL("") == nil)
    }
}
