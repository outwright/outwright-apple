// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

@Suite struct InstallIDTests {
    @Test func anInstallKeepsOneRandomID() throws {
        let defaults = try #require(UserDefaults(suiteName: "install-\(UUID().uuidString)"))
        let id = InstallID.current(defaults)
        #expect(UUID(uuidString: id) != nil)
        #expect(id == id.lowercased())
        #expect(InstallID.current(defaults) == id)
        let other = try #require(UserDefaults(suiteName: "install-\(UUID().uuidString)"))
        #expect(InstallID.current(other) != id)
    }

    @Test func aKeptValueThatIsNoIDIsReplaced() throws {
        let defaults = try #require(UserDefaults(suiteName: "install-\(UUID().uuidString)"))
        defaults.set("not an id", forKey: InstallID.key)
        let id = InstallID.current(defaults)
        #expect(UUID(uuidString: id) != nil)
        #expect(InstallID.current(defaults) == id)
    }
}
