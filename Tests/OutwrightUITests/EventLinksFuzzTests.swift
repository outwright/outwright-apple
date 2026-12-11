// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// An event's text of random scalars, as a server may send it, looked through for links.
@Suite struct EventLinksFuzzTests {
    @Test func survivesArbitraryText() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let scalars = (0..<Int.random(in: 0..<300, using: &generator)).compactMap { _ in
                UnicodeScalar(UInt32.random(in: 0..<0x2_0000, using: &generator))
            }
            let text = String(String.UnicodeScalarView(scalars))
            #expect(EventLinks.find(in: text).allSatisfy { ["http", "https"].contains($0.scheme ?? "") })
        }
    }
}
