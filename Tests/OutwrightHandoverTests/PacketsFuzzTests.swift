// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Testing

@testable import OutwrightHandover

/// OpenPGP packets of random bytes, as a setup file of any origin holds them.
@Suite struct PacketsFuzzTests {
    @Test func readsArbitraryBytesWithoutCrashing() {
        var random = SplitMix64(seed: 0xbad_5eed)
        for round in 0..<4_000 {
            let count = Int(random.next() % 2_049)
            var bytes = (0..<count).map { _ in UInt8(truncatingIfNeeded: random.next()) }
            // Half of them start like an OpenPGP-format header, so the length paths are reached.
            if round.isMultiple(of: 2), !bytes.isEmpty { bytes[0] |= 0xC0 }
            if let packets = try? Packets.read(bytes, maxPackets: 8) {
                #expect(packets.reduce(0) { $0 + $1.body.count } <= bytes.count)
            }
        }
    }
}
