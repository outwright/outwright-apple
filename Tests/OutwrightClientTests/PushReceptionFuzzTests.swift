// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

/// A push's user info of any shape, as the relay or anyone else may send it, gives a subscription
/// id within its limit or none, never a trap.
@Suite struct PushReceptionFuzzTests {
    @Test func aPushOfAnyUserInfoReadsWithoutTrapping() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let length = Int.random(in: 0...300, using: &rng)
            let bytes = (0..<length).map { _ in UInt8.random(in: 0...255, using: &rng) }
            let text = String(decoding: bytes, as: UTF8.self)
            let values: [Any] = [text, bytes, length, Data(bytes), [text: length], NSNull()]
            let key: AnyHashable = Bool.random(using: &rng) ? "s" : AnyHashable(text)
            let info: [AnyHashable: Any] = [key: values[Int.random(in: 0..<values.count, using: &rng)]]
            if let id = PushReception.subscription(info) {
                #expect(!id.isEmpty && id.utf8.count <= 128)
            }
        }
    }
}
