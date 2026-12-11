// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import Testing

/// An event's time as the engine sends it, of random text.
@Suite struct EditTimeFuzzTests {
    /// The reader never traps on any text, and what it reads it writes back the same.
    @Test func editTimesSurviveArbitraryText() {
        var generator = SystemRandomNumberGenerator()
        let pieces = ["2026", "-", "11", "20", "T", ":", "09", "00", "Z", "[", "]", "Europe/Stockholm", "\n", "\u{0}",
                      "é", "9999", "0000", "60", "+01:00"]
        for _ in 0..<5_000 {
            var text = ""
            for _ in 0..<Int.random(in: 0...12, using: &generator) { text += pieces.randomElement(using: &generator) ?? "" }
            if let time = EditTime(text: text) { #expect(EditTime(text: time.text) == time, "\(text)") }
        }
        var bytes = [UInt8](repeating: 0, count: 64)
        for _ in 0..<2_000 {
            for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255, using: &generator) }
            _ = EditTime(text: String(decoding: bytes, as: UTF8.self))
        }
    }
}
