// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

/// `push.status`' answer of random bytes, or of a well-formed status with any account fields, is
/// read or refused, never a trap.
@Suite struct PushStatusFuzzTests {
    @Test func aPushStatusAnswerOfAnyBytesReadsWithoutTrapping() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let answer = Data((0..<Int.random(in: 0...600, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            _ = try? JSONDecoder().decode(PushStatus.self, from: answer)
        }
    }

    @Test func aPushStatusWithAnyAccountFieldsReadsWithoutTrapping() {
        var rng = SystemRandomNumberGenerator()
        let values = ["true", "false", "null", "0", "\"\"", "\"x\"", "[]", "{}", "1e999", "\"\\u0000\""]
        let keys = ["account", "enabled", "offered", "guide", "address", "address_active", "address_dropped", "other"]
        for _ in 0..<300 {
            let fields = keys.filter { _ in Bool.random(using: &rng) }
                .map { "\"\($0)\":\(values.randomElement(using: &rng) ?? "null")" }
            let answer = Data("{\"offered\":true,\"accounts\":[{\(fields.joined(separator: ","))}]}".utf8)
            _ = try? JSONDecoder().decode(PushStatus.self, from: answer)
        }
    }
}
