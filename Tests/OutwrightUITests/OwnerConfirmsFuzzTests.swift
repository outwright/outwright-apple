// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import Testing

@testable import OutwrightUI

/// The report of a confirm the daemon asks the owner, as the daemon may send it.
@MainActor @Suite struct OwnerConfirmsFuzzTests {
    private func text(_ generator: inout SplitMix64) -> String {
        let pieces = ["a", "key", ": ", "\n", "\r", "\u{202E}", "\u{2028}", "\u{0}", "é", "\u{1F600}", " "]
        var out = ""
        for _ in 0..<Int.random(in: 0...40, using: &generator) {
            if Bool.random(using: &generator) {
                out += pieces.randomElement(using: &generator) ?? ""
            } else if let scalar = Unicode.Scalar(UInt32.random(in: 0...0x10FFFF, using: &generator)) {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private func value(_ generator: inout SplitMix64, depth: Int) -> JSONValue {
        switch Int.random(in: 0..<(depth > 3 ? 4 : 6), using: &generator) {
        case 0: return .null
        case 1: return .bool(Bool.random(using: &generator))
        case 2: return .number(Double.random(in: -1e300...1e300, using: &generator))
        case 3: return .string(text(&generator))
        case 4: return .array((0..<Int.random(in: 0...4, using: &generator)).map { _ in value(&generator, depth: depth + 1) })
        default:
            var fields: [String: JSONValue] = [:]
            for _ in 0..<Int.random(in: 0...4, using: &generator) { fields[text(&generator)] = value(&generator, depth: depth + 1) }
            return .object(fields)
        }
    }

    /// Any report is read without a trap, within the caps, and no line holds a line break or a direction mark.
    @Test func anyReportGivesCappedSingleLines() {
        var generator = SplitMix64(state: 41)
        for _ in 0..<3_000 {
            var fields: [String: JSONValue] = [:]
            for _ in 0..<Int.random(in: 0...30, using: &generator) { fields[text(&generator)] = value(&generator, depth: 0) }
            let maxLines = Int.random(in: 0...12, using: &generator)
            let maxLine = Int.random(in: 0...80, using: &generator)
            let lines = OwnerConfirms.lines(.object(fields), maxLines: maxLines, maxLine: maxLine)
            #expect(lines.count <= maxLines + 1)
            for line in lines {
                #expect(line.count <= max(maxLine, 12))
                #expect(!line.unicodeScalars.contains { "\n\r\u{2028}\u{2029}\u{202E}".unicodeScalars.contains($0) })
            }
        }
        _ = OwnerConfirms.lines(nil)
        _ = OwnerConfirms.lines(.string("x"))
    }
}
