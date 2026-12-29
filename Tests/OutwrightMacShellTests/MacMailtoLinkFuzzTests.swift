// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightMacShell
import Testing

/// Links as any app could open them on the Mac app: read without a trap, a mailto link handed on to
/// compose as it came (the engine reads it), and no other scheme taken for one.
@Suite struct MacMailtoLinkFuzzTests {
    @Test func anyLinkIsReadAndOnlyAMailtoLinkOpensCompose() {
        var rng = SystemRandomNumberGenerator()
        let pieces = ["mailto:", "MAILTO:", "mailto", "outwright://", "https://", "anna@example.org", ",", "?", "&", "subject=",
            "body=", "%0D%0A", "%", "=", "message", "event", "#", "\u{202E}", " "]
        for _ in 0..<5_000 {
            let text = (0..<Int.random(in: 1...8, using: &rng)).map { _ in pieces.randomElement(using: &rng) ?? "" }.joined()
            guard let url = URL(string: text) else { continue }
            let link = MacLink(url: url)
            if case .compose(let mailto) = link {
                #expect(url.scheme?.lowercased() == "mailto" && mailto == url.absoluteString, "\(text)")
            } else if url.scheme?.lowercased() == "mailto" {
                Issue.record("a mailto link opened no compose: \(text)")
            }
        }
    }
}
