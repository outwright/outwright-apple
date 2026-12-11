// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

/// Socket addresses of random bytes, as a neighbour on the network may announce them.
@Suite struct NeighbourAddressFuzzTests {
    private let interfaces: [UInt32: String] = [4: "en0", 9: "awdl0"]
    private var zone: (UInt32) -> String? { { interfaces[$0] } }

    @Test func anyBytesAreReadWithoutTrapping() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<2_000 {
            let count = Int.random(in: 0...40, using: &generator)
            var bytes = (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
            if bytes.count > 1, Bool.random(using: &generator) { bytes[1] = Bool.random(using: &generator) ? 2 : 30 }
            for address in PlatformCodes.neighbourAddresses([Data(bytes)], zone: zone) {
                #expect(!address.host.isEmpty && address.port > 0 && address.port <= 65_535)
            }
        }
    }
}
