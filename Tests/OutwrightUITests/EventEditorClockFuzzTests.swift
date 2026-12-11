// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// A typed time of random text.
@MainActor @Suite struct EventEditorClockFuzzTests {
    @Test func anyTextIsReadWithoutTrapping() {
        for _ in 0..<500 {
            let length = Int.random(in: 0...12)
            let scalars = (0..<length).compactMap { _ in UnicodeScalar(UInt32.random(in: 0...0x2FFF)) }
            let text = String(String.UnicodeScalarView(scalars))
            if let minutes = EventEditorModel.minuteOfDay(typed: text) { #expect((0..<1_440).contains(minutes)) }
        }
    }
}
