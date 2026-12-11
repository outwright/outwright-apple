// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Testing

@testable import OutwrightUI

/// A sender's address of random text, as the engine may send it, offered for always downloading
/// pictures.
@Suite struct PictureSendersFuzzTests {
    /// Any text the engine might send is read without a trap, and what is offered holds none of
    /// the hidden scalars, its domain always the address's own.
    @Test func anyTextIsOfferedSafely() {
        let seed = UInt64.random(in: 0...UInt64.max)
        var generator = SplitMix64(state: seed)
        let table = hiddenScalars.sorted().compactMap(Unicode.Scalar.init)
        let pieces: [String] = ["a", "B", "@", ".", "-", "é", "xn--", "org", "example", "\u{1F600}"]
        for _ in 0..<3000 {
            var text = ""
            for _ in 0..<Int.random(in: 0...12, using: &generator) {
                switch Int.random(in: 0..<3, using: &generator) {
                case 0: text += pieces.randomElement(using: &generator) ?? ""
                case 1: if let scalar = table.randomElement(using: &generator) { text.unicodeScalars.append(scalar) }
                default:
                    if let scalar = Unicode.Scalar(UInt32.random(in: 0...0x10FFFF, using: &generator)) {
                        text.unicodeScalars.append(scalar)
                    }
                }
            }
            let domain = text.split(separator: "@").last.map(String.init)
            guard let offer = PictureSenderOffer.of(text, domain: domain, shownAddress: text, shownDomain: domain)
            else { continue }
            let shown = [offer.address, offer.shownAddress, offer.domain ?? "", offer.shownDomain ?? ""]
            #expect(
                !shown.contains { $0.unicodeScalars.contains { hiddenScalars.contains($0.value) } },
                "seed \(seed): \(text.debugDescription)")
            if let own = offer.domain { #expect(offer.address.hasSuffix("@" + own), "seed \(seed)") }
        }
    }
}
