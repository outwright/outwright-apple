// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

/// A `fault` broadcast of random bytes, or with any kind and detail, is read or refused, never a trap.
@Suite struct FaultBroadcastFuzzTests {
    @Test func aFaultBroadcastOfAnyBytesReadsWithoutTrapping() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let bytes = Data((0..<Int.random(in: 0...600, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            _ = try? JSONDecoder().decode(EngineEvent.self, from: bytes).faultBroadcast
        }
    }

    @Test func aFaultBroadcastWithAnyFieldsReadsWithinItsLimits() {
        var rng = SystemRandomNumberGenerator()
        let values = ["true", "null", "0", "\"\"", "\"x\"", "[]", "{}", "1e999", "\"\\u0000\"", "\"\(String(repeating: "😀", count: 3_000))\""]
        for _ in 0..<300 {
            let fields = ["kind", "detail", "other"].filter { _ in Bool.random(using: &rng) }
                .map { "\"\($0)\":\(values.randomElement(using: &rng) ?? "null")" }
            let json = Data("{\"protocol\":1,\"type\":\"fault\",\"payload\":{\(fields.joined(separator: ","))}}".utf8)
            let fault = (try? JSONDecoder().decode(EngineEvent.self, from: json))?.faultBroadcast
            #expect((fault?.kind.count ?? 0) <= FaultBroadcast.longestKind)
            #expect((fault?.detail.count ?? 0) <= FaultBroadcast.longestDetail)
        }
    }
}
