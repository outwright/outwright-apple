// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightClient

/// The protocol's lines out of random bytes as they come from the engine: split anywhere, they come
/// out whole and in order.
@Suite struct LineFramerFuzzTests {
    /// Lines of any bytes but the newline, empty ones among them, `limit` at most.
    private func lines(_ count: Int, limit: Int, _ rng: inout some RandomNumberGenerator) -> [Data] {
        (0..<count).map { _ in
            Data((0..<Int.random(in: 0...limit, using: &rng)).map { _ in
                var byte = UInt8.random(in: 0...255, using: &rng)
                if byte == 0x0A { byte = 0x0B }
                return byte
            })
        }
    }

    @Test func linesSplitAnywhereComeOutWholeAndInOrder() throws {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<100 {
            let limit = Int.random(in: 1...70_000, using: &rng)
            let sent = lines(Int.random(in: 0...20, using: &rng), limit: limit, &rng)
            var stream = Data()
            for line in sent { stream += line + Data([0x0A]) }
            var framer = LineFramer(limit: limit)
            var got: [Data] = []
            var at = 0
            while at < stream.count {
                let piece = min(Int.random(in: 1...max(1, stream.count / 3), using: &rng), stream.count - at)
                got += try framer.push(stream.subdata(in: at..<(at + piece)))
                at += piece
            }
            #expect(got == sent.filter { !$0.isEmpty })
        }
    }
}
