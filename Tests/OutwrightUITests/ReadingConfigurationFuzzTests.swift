// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// Mail HTML of random text, through the cleaners that run before a message is shown.
@MainActor @Suite struct ReadingConfigurationFuzzTests {
    @Test func theHTMLCleanersSurviveArbitraryText() {
        var generator = SystemRandomNumberGenerator()
        let alphabet = Array("<>/\"' =linkmetastylescripthead-equivLINKMETAautofocusAUTOFOCUS\n\té")
        for _ in 0..<2_000 {
            let length = Int.random(in: 0..<200, using: &generator)
            let text = String((0..<length).map { _ in alphabet.randomElement(using: &generator) ?? "<" })
            let cleaned = ReadingConfiguration.withoutDirectives(text)
            #expect(cleaned.count <= text.count * 4)
            #expect(ReadingConfiguration.withoutAutofocus(text).unicodeScalars.count <= text.unicodeScalars.count * 2)
        }
    }
}
