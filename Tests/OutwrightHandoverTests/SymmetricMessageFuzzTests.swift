// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Testing

@testable import OutwrightHandover

/// A sealed message of random bytes, or one changed at random, as a setup file of any origin may be.
@Suite struct SymmetricMessageFuzzTests {
    @Test func opensArbitraryBytesWithoutCrashing() throws {
        var random = SplitMix64(seed: 0x5e7_0f11e)
        for _ in 0..<2_000 {
            let count = Int(random.next() % 4_097)
            let bytes = (0..<count).map { _ in UInt8(truncatingIfNeeded: random.next()) }
            _ = try? SymmetricMessage.open(bytes, passphrase: SymmetricMessageTests.passphrase)
        }
        let sealed = try SymmetricMessage.seal(
            Array("mutate me".utf8), passphrase: SymmetricMessageTests.passphrase, parameters: SymmetricMessageTests.tiny)
        // The Argon2 cost octets (24...26) are left alone: changing them only makes a valid, slower key derivation,
        // which refusesCostlyArgon2Parameters covers.
        let positions = (0..<sealed.count).filter { !(24...26).contains($0) }
        for round in 0..<2_000 {
            var mutated = sealed
            let position = positions[Int(random.next() % UInt64(positions.count))]
            switch round % 4 {
            case 0: mutated = Array(mutated.prefix(position))
            case 1: mutated.insert(UInt8(truncatingIfNeeded: random.next()), at: position)
            default: mutated[position] ^= UInt8(truncatingIfNeeded: random.next() | 1)
            }
            _ = try? SymmetricMessage.open(mutated, passphrase: SymmetricMessageTests.passphrase)
        }
    }
}
