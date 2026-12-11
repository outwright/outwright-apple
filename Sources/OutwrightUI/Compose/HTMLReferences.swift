// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// An attribute's value as a browser reads it: its character references (`&#64;`, `&#x40;`,
/// `&amp;` and the few named ones an address holds) read, so a content id compares as the page
/// shows it. One that can't be read stays as written.
enum HTMLReferences {
    /// The named references an address may hold.
    private static let named: [String: Character] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"]
    /// The longest reference read, after its `&`.
    private static let longest = 10

    static func decoded(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = text[...]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semicolon = after.prefix(longest).firstIndex(of: ";"),
                let character = character(String(after[..<semicolon])) {
                out.append(character)
                rest = after[after.index(after: semicolon)...]
            } else {
                out.append("&")
                rest = after
            }
        }
        return out + rest
    }

    /// The character a reference's name (between `&` and `;`) stands for; nil when it is none.
    private static func character(_ name: String) -> Character? {
        guard name.hasPrefix("#") else { return named[name.lowercased()] }
        let digits = name.dropFirst()
        let value = digits.first.map { "xX".contains($0) } == true
            ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
        guard let value, value != 0, let scalar = Unicode.Scalar(value) else { return nil }
        return Character(scalar)
    }
}
