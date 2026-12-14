// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

/// `accounts.list`'s `leaving` rows, of any bytes or of any values, are read or refused, never a
/// trap, and a row read never counts below nothing or deletes past all.
@Suite struct LeavingAccountFuzzTests {
    @Test func aLeavingRowOfAnyBytesReadsWithoutTrapping() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let answer = Data((0..<Int.random(in: 0...400, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            _ = try? JSONDecoder().decode([EngineLeavingAccount].self, from: answer)
        }
    }

    @Test func aLeavingRowOfAnyValuesKeepsItsCountsWithinReason() throws {
        var rng = SystemRandomNumberGenerator()
        let numbers = ["0", "-1", "1", "9223372036854775807", "-9223372036854775808", "1e300", "2.5", "\"7\"", "null", "true"]
        func value() -> String {
            numbers.randomElement(using: &rng) ?? "0"
        }
        for _ in 0..<2000 {
            var fields: [String] = []
            if Bool.random(using: &rng) { fields.append("\"id\": \"a\(Int.random(in: 0...9, using: &rng))\"") }
            if Bool.random(using: &rng) { fields.append("\"address\": \(Bool.random(using: &rng) ? "\"a@example.org\"" : value())") }
            if Bool.random(using: &rng) { fields.append("\"deleted\": \(value())") }
            if Bool.random(using: &rng) { fields.append("\"total\": \(value())") }
            let row = Data("{\(fields.joined(separator: ", "))}".utf8)
            guard let read = try? JSONDecoder().decode(EngineLeavingAccount.self, from: row) else { continue }
            #expect(read.progress.total >= 0)
            #expect(read.progress.deleted >= 0 && read.progress.deleted <= read.progress.total)
        }
    }
}
