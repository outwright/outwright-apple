// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import Testing

@testable import OutwrightUI

/// A message's header block as a sender may write it: any names and values, any number of fields.
@MainActor @Suite struct MessageHeadersFuzzTests {
    /// Any fields are read without a trap, at most `headerLimit` of them, each line within `headerLineBytes` bytes.
    @Test func anyHeadersAreShownWithinTheLimits() {
        var generator = SplitMix64(state: 53)
        for _ in 0..<500 {
            func text(_ most: Int) -> String {
                var out = ""
                for _ in 0..<Int.random(in: 0...most, using: &generator) {
                    if let scalar = Unicode.Scalar(UInt32.random(in: 0...0x10FFFF, using: &generator)) {
                        out.unicodeScalars.append(scalar)
                    }
                }
                return out
            }
            let fields = (0..<Int.random(in: 0...40, using: &generator)).map { _ in
                MailHeaderField(name: text(12), value: text(Bool.random(using: &generator) ? 12 : 300))
            }
            let limit = Int.random(in: 0...45, using: &generator)
            let bytes = Int.random(in: 0...200, using: &generator)
            let shown = MessageContent(MailMessage(id: "m", headers: fields), headerLimit: limit, headerLineBytes: bytes)
                .headerText
            // Each field: its line cut at `bytes` plus the ellipsis, and the line break between.
            #expect(shown.utf8.count <= min(limit, fields.count) * (bytes + 4))
            if limit == 0 { #expect(shown.isEmpty) }
        }
    }
}
