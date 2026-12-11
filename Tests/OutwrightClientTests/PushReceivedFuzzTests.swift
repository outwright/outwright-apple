// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

/// `push.received`'s answer of random bytes is read or refused, never a trap.
@Suite struct PushReceivedFuzzTests {
    @Test func aPushReceivedAnswerOfAnyBytesReadsWithoutTrapping() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let answer = Data((0..<Int.random(in: 0...600, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            _ = try? JSONDecoder().decode(PushReceived.self, from: answer)
        }
    }
}
