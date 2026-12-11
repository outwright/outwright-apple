// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// Attachments of random bytes and declared types, as a sender may make them (#174).
@Suite struct AttachmentContentFuzzTests {
    private func attachment(_ name: String, _ type: String, _ data: Data) -> MailAttachmentData {
        MailAttachmentData(name: name, type: type, data: data)
    }

    @Test func arbitraryBytesNeverTrapAndOnlyAKnownKindReachesQuickLook() {
        var generator = SplitMix64(state: 174)
        let types = ["application/pdf", "image/png", "application/octet-stream", "", "text/plain", "x/y;z", "audio/mp4"]
        let heads: [[UInt8]] = [
            [], [0x25, 0x50, 0x44, 0x46], [0x50, 0x4B, 0x03, 0x04], [0x89, 0x50, 0x4E, 0x47], [0, 0, 0, 0x20],
            [0, 0, 0, 0x18] + Array("ftyp".utf8), Array("BM".utf8), [0xFF, 0xFB], [0xFF, 0xF1], Array("RIFF".utf8), [0xEF, 0xBB, 0xBF]
        ]
        for _ in 0..<5_000 {
            let tail = (0..<Int.random(in: 0..<24, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            let data = Data((heads.randomElement(using: &generator) ?? []) + tail)
            let sent = attachment("a.pdf", types.randomElement(using: &generator) ?? "", data)
            let kind = AttachmentContent.quickLookExtension(for: sent)
            #expect(kind.map(AttachmentFiles.quickLookExtensions.contains) ?? true)
            if AttachmentFiles.presentation(sent) == .quickLook { #expect(kind != nil) }
            // Whatever the bytes, a verified kind is never one of the web kinds.
            #expect(!["html", "htm", "svg", "xml"].contains(kind ?? ""))
            _ = AttachmentContent.looksLikeText(data)
        }
    }
}
