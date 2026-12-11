// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightClient

/// The protocol's lines out of the bytes as they come: split anywhere, they come out whole and in
/// order; one longer than the limit is malformed, never a buffer without end.
@Suite struct LineFramerTests {
    /// A stream cut in two at every byte, or fed a byte at a time, gives the same lines, whole and
    /// in order, the empty ones left out.
    @Test func linesSplitAnywhereComeOutWholeAndInOrder() throws {
        let sent = [Data("abc".utf8), Data(), Data([0x00, 0xFF]), Data(repeating: 0x78, count: 16), Data("d".utf8)]
        var stream = Data()
        for line in sent { stream += line + Data([0x0A]) }
        let expected = sent.filter { !$0.isEmpty }
        for cut in 0...stream.count {
            var framer = LineFramer(limit: 16)
            let got = try framer.push(stream.prefix(cut)) + framer.push(stream.dropFirst(cut))
            #expect(got == expected, "cut at \(cut)")
        }
        var framer = LineFramer(limit: 16)
        var got: [Data] = []
        for byte in stream { got += try framer.push(Data([byte])) }
        #expect(got == expected)
    }

    /// A line at the limit that comes in many pieces is looked through once, not again with every
    /// piece: after each piece the framer knows all it holds has no newline, so the next is looked
    /// through from its own start.
    @Test func testFramerLinear() throws {
        let limit = 32 << 20
        let piece = Data(repeating: 0x61, count: 64 * 1024)
        var framer = LineFramer(limit: limit)
        var sent = 0
        while sent + piece.count < limit {
            #expect(try framer.push(piece).isEmpty)
            sent += piece.count
            #expect(framer.searched == sent)
        }
        let lines = try framer.push(Data([0x0A]))
        #expect(lines.count == 1 && lines.first?.count == sent)
        #expect(framer.searched == 0)
    }

    @Test func aLineOverTheLimitIsMalformedWholeOrInPieces() {
        var whole = LineFramer(limit: 8)
        #expect(throws: ClientError.malformed) { _ = try whole.push(Data("123456789\n".utf8)) }
        var unended = LineFramer(limit: 8)
        #expect(throws: ClientError.malformed) {
            _ = try unended.push(Data("12345".utf8))
            _ = try unended.push(Data("6789".utf8))
        }
        var atTheLimit = LineFramer(limit: 8)
        #expect((try? atTheLimit.push(Data("12345678\n".utf8))) == [Data("12345678".utf8)])
    }
}
