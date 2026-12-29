// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightHandover

/// What the owner types, words of the list or anything: it reads as six or eight listed words, or
/// is refused with a `SetupError`.
@Suite struct PassphraseFuzzTests {
    @Test func typedReadsAsListedWordsOrIsRefused() throws {
        let list = try WordList.words()
        let separators = [" ", "-", "  ", " - ", "\t", "\n", "", "\u{00A0}"]
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            var typed = ""
            for _ in 0..<Int.random(in: 0..<12, using: &generator) {
                if Bool.random(using: &generator), let word = list.randomElement(using: &generator) {
                    typed += Bool.random(using: &generator) ? word.uppercased() : word
                } else {
                    let scalars = (0..<Int.random(in: 0..<6, using: &generator)).compactMap { _ in
                        Unicode.Scalar(UInt32.random(in: 0...0x2FFF, using: &generator))
                    }
                    typed += String(String.UnicodeScalarView(scalars))
                }
                typed += separators.randomElement(using: &generator) ?? " "
            }
            do {
                let pass = try Passphrase(typed: typed)
                #expect([6, 8].contains(pass.words.count))
                #expect(pass.words.allSatisfy { list.contains($0) })
            } catch {
                _ = error as SetupError
            }
        }
    }
}
