// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// Mail HTML of random text and bytes, turned for dark mode.
@Suite struct DarkColorsFuzzTests {
    @Test func arbitraryTextNeverTraps() {
        var generator = SystemRandomNumberGenerator()
        let alphabet = Array("<>/\"'=;:{}()#!-*abcdefrgbcolorstylebgcolorurl0123456789 \n\té")
        for _ in 0..<3_000 {
            let length = Int.random(in: 0..<200, using: &generator)
            let text = String((0..<length).map { _ in alphabet.randomElement(using: &generator) ?? "<" })
            _ = DarkColors.adapt(text)
        }
        for _ in 0..<500 {
            let bytes = (0..<Int.random(in: 0..<300, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            _ = DarkColors.adapt(String(decoding: bytes, as: UTF8.self))
        }
    }

    @Test func anyColourInAnyRoleMapsWithoutTrapping() {
        var generator = SystemRandomNumberGenerator()
        let roles: [DarkColors.Role] = [.text, .background, .border]
        for _ in 0..<5_000 {
            let channels = (0..<4).map { _ in Double.random(in: -2...3, using: &generator) }
            let token = "rgba(\(channels[0] * 255), \(channels[1] * 255), \(channels[2] * 255), \(channels[3]))"
            for role in roles {
                guard let turned = DarkColors.turned(token, as: role) else { continue }
                #expect(RGBA(turned) != nil)
            }
        }
    }
}
