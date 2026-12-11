// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import Testing

@testable import OutwrightUI

/// An account's badge carries the owner's initials for it, else its name's.
@Suite struct AccountInitialsTests {
    private func account(_ name: String, initials: String = "") -> EngineAccount {
        EngineAccount(
            id: "a1", name: name, senderName: "Göran Ekström", initials: initials, address: "goran@example.org",
            provider: "standard", sync: AccountSync(state: nil, pending: 0))
    }

    @Test func theBadgeTakesTheNamesInitials() {
        #expect(account("Brightpost").badgeInitials == "B")
        #expect(account("Bright Keep").badgeInitials == "BK")
        #expect(account("42letters").badgeInitials == "4")
    }

    /// Only an account's name gives a digit: a person's avatar keeps to letters.
    @Test func aPersonsAvatarKeepsToLetters() {
        #expect(Avatar.initials(name: "Support Team 24", email: "support@example.org") == "ST")
    }

    /// The field takes what the engine keeps: three characters as it counts them, no spaces.
    @Test func typedInitialsAreWhatTheEngineTakes() {
        #expect(AccountNames.typedInitials("A B") == "AB")
        #expect(AccountNames.typedInitials("abcd") == "abc")
        #expect(AccountNames.typedInitials("E\u{301}FG") == "E\u{301}F")
    }

    @Test func theOwnersInitialsComeFirst() {
        #expect(account("Brightpost", initials: "vs").badgeInitials == "VS")
        #expect(account("Brightpost", initials: "ABC").badgeInitials == "ABC")
    }
}

/// What leaving an account's settings sends: only the names the owner changed, trimmed.
@Suite struct AccountNamesEditedTests {
    private let account = EngineAccount(
        id: "a1", name: "Brightpost", senderName: "Göran Ekström", initials: "", address: "goran@example.org",
        provider: "standard", sync: AccountSync(state: nil, pending: 0))

    @Test func nothingChangedSendsNothing() {
        #expect(AccountNames.edited(account, name: " Brightpost ", senderName: "Göran Ekström", initials: "").isEmpty)
    }

    @Test func eachChangeIsSentTrimmed() {
        let edited = AccountNames.edited(account, name: " Work ", senderName: "Göran E", initials: " vk ")
        #expect(edited == AccountNames(name: "Work", senderName: "Göran E", initials: "vk"))
    }

    @Test func aBlankNameGivesTheDomainsBack() {
        #expect(AccountNames.edited(account, name: "  ", senderName: "Göran Ekström", initials: "") == AccountNames(name: ""))
    }
}
