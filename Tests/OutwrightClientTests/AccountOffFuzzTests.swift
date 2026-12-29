// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

/// `accounts.list`'s rows, of any `off` value, are read or refused, never a trap; an account is off
/// only when the engine says so with a true.
@Suite struct AccountOffFuzzTests {
    @Test func anAccountRowOfAnyOffReadsWithoutTrapping() {
        var rng = SystemRandomNumberGenerator()
        let values = ["true", "false", "null", "0", "1", "\"yes\"", "\"true\"", "[]", "{}", "1e300", "-1"]
        for _ in 0..<2000 {
            var fields = ["\"id\": \"a\(Int.random(in: 0...9, using: &rng))\""]
            let off = values.randomElement(using: &rng) ?? "true"
            if Bool.random(using: &rng) { fields.append("\"off\": \(off)") }
            if Bool.random(using: &rng) { fields.append("\"address\": \"a@example.org\"") }
            let row = Data("{\(fields.joined(separator: ", "))}".utf8)
            guard let read = try? JSONDecoder().decode(EngineAccount.self, from: row) else { continue }
            if read.off { #expect(fields.contains("\"off\": true")) }
        }
    }

    @Test func anAccountRowOfAnyBytesReadsWithoutTrapping() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let answer = Data((0..<Int.random(in: 0...400, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            _ = try? JSONDecoder().decode([EngineAccount].self, from: answer)
        }
    }
}
