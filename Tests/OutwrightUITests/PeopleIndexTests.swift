// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Testing

@testable import OutwrightUI

@Suite struct PeopleIndexTests {
    @Test func fullNameFindsThePerson() {
        #expect(PeopleIndex.matches(name: "Anna Svensson", email: "a.s@example.org", "anna s"))
        #expect(PeopleIndex.matches(name: "Anna Svensson", email: "a.s@example.org", "Sven ann"))
        #expect(PeopleIndex.matches(name: "Anna Svensson", email: "a.s@example.org", "a.s@"))
        #expect(!PeopleIndex.matches(name: "Anna Svensson", email: "a.s@example.org", "anna b"))
    }
}
