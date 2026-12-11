// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// A tapped new-mail notice names its message in `userInfo`, as `SystemNewMailNotices` writes it:
/// the message by the engine's id. A notice posted before the upgrade names the Swift store's
/// number, which is some other message on the engine (or none): it opens its account's Inbox, never
/// a message.
@Suite struct MessageRequestTests {
    @Test func aNumberFromBeforeTheUpgradeNamesNoMessage() {
        #expect(MessageRequest(userInfo: ["message": Int64(7)]) == nil)
        #expect(MessageRequest(userInfo: ["message": 7]) == nil)
    }

    /// The account it names, in the Swift model's upper case, is the engine's in lower case.
    @Test func aNoticeFromBeforeTheUpgradeOpensItsAccountsInbox() {
        let id = UUID()
        let request = MessageRequest(userInfo: ["account": id.uuidString, "message": Int64(42)])
        #expect(request?.message == nil)
        #expect(request?.account == id.uuidString.lowercased())
    }

    @Test func theEnginesIDNamesTheMessage() {
        #expect(MessageRequest(userInfo: ["message": "m7"])?.message == "m7")
    }

    @Test func nothingNamesNoMessage() {
        #expect(MessageRequest(userInfo: [:]) == nil)
    }

    /// The summary of many names only its account: its Inbox opens.
    @Test func anAccountAloneNamesItsInbox() {
        let id = UUID()
        let request = MessageRequest(userInfo: ["account": id.uuidString])
        #expect(request?.message == nil)
        #expect(request?.account == id.uuidString)
    }

    @Test func textIsNoMessage() {
        #expect(MessageRequest(userInfo: ["message": "x"]) == nil)
        #expect(MessageRequest(userInfo: ["message": Int64(-3)]) == nil)
    }
}

/// A push's notification names its mail as a local notice does (the account's id and the
/// message's engine id), so a tap opens it.
@Suite struct PushTapTests {
    let account = UUID().uuidString.lowercased()

    @Test func userInfoNamesAccountAndMessage() {
        let request = MessageRequest(userInfo: ["account": account, "message": "m42"])
        #expect(request?.message == "m42")
        #expect(request?.account == account)
    }

    @Test func userInfoWithoutAMessageNamesTheAccount() {
        let request = MessageRequest(userInfo: ["account": account])
        #expect(request?.message == nil)
        #expect(request?.account == account)
    }

    @Test func aPushNamesItsMessage() {
        let info: [AnyHashable: Any] = [
            "account": account, "message": "m42", "s": "sub-1", "aps": ["alert": ["loc-key": "push.newMail"]]
        ]
        #expect(MessageRequest(userInfo: info)?.message == "m42")
    }
}
