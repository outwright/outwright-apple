// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// DarkColors' reading of CSS: a style sheet's rules, a list of declarations, and the colours in a value.
extension DarkColors {
    /// A style sheet: the declarations in each rule turned, selectors and at-rules as they are.
    static func sheet(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var depth = 0
        var start = 0
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "/"), bytes.indices.contains(index + 1), bytes[index + 1] == UInt8(ascii: "*") {
                index = commentEnd(bytes, from: index)
                continue
            }
            if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                index = (bytes[(index + 1)...].firstIndex(of: byte) ?? bytes.count - 1) + 1
                continue
            }
            switch byte {
            case UInt8(ascii: "{"):
                if depth == 0, isDarkSchemeRule(Array(bytes[start..<index])) {
                    // The message dresses itself for dark mode here: its colours stay as written.
                    let end = blockEnd(bytes, from: index)
                    out.append(contentsOf: bytes[start..<end])
                    start = end
                    index = end
                    continue
                }
                // What came before was a selector or an at-rule.
                out.append(contentsOf: bytes[start...index])
                depth += 1
                start = index + 1
            case UInt8(ascii: ";") where depth > 0, UInt8(ascii: "}"):
                let part = Array(bytes[start..<index])
                out.append(contentsOf: depth > 0 ? declaration(part) : part)
                out.append(byte)
                if byte == UInt8(ascii: "}") { depth = max(0, depth - 1) }
                start = index + 1
            default:
                break
            }
            index += 1
        }
        let rest = Array(bytes[min(start, bytes.count)...])
        out.append(contentsOf: depth > 0 ? declaration(rest) : rest)
        return out
    }

    private static func isDarkSchemeRule(_ prelude: [UInt8]) -> Bool {
        let text = (String(bytes: prelude.map(CSSByte.lower), encoding: .utf8) ?? "")
        return text.contains("prefers-color-scheme") && text.contains("dark")
    }

    /// The position after the block whose `{` is at `open`, braces counted; the end when it never closes.
    private static func blockEnd(_ bytes: [UInt8], from open: Int) -> Int {
        var depth = 0
        var index = open
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: "}"):
                depth -= 1
                if depth == 0 { return index + 1 }
            default: break
            }
            index += 1
        }
        return bytes.count
    }

    /// The message's HTML with its `prefers-color-scheme: dark` conditions made ones that never hold,
    /// so a message shown as written keeps its light design while the web view is in dark mode.
    static func withoutDarkSchemeRules(_ html: String) -> String {
        html.replacingOccurrences(
            of: #"(?i)(prefers-color-scheme\s*:\s*)dark"#, with: "$1none", options: .regularExpression)
    }

    /// A list of declarations (a `style` attribute).
    static func declarations(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var start = 0
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                index = (bytes[(index + 1)...].firstIndex(of: byte) ?? bytes.count - 1) + 1
                continue
            }
            if byte == UInt8(ascii: ";") {
                out.append(contentsOf: declaration(Array(bytes[start..<index])))
                out.append(byte)
                start = index + 1
            }
            index += 1
        }
        out.append(contentsOf: declaration(Array(bytes[min(start, bytes.count)...])))
        return out
    }

    private static func commentEnd(_ bytes: [UInt8], from: Int) -> Int {
        var index = from + 2
        while index + 1 < bytes.count {
            if bytes[index] == UInt8(ascii: "*"), bytes[index + 1] == UInt8(ascii: "/") { return index + 2 }
            index += 1
        }
        return bytes.count
    }

    /// One `property: value`: the colours in its value turned when the property is one that colours.
    static func declaration(_ bytes: [UInt8]) -> [UInt8] {
        guard let colon = bytes.firstIndex(of: UInt8(ascii: ":")) else { return bytes }
        let property = (String(bytes: bytes[..<colon].map(CSSByte.lower), encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let role = role(of: property) else { return bytes }
        return Array(bytes[...colon]) + value(Array(bytes[(colon + 1)...]), as: role)
    }

    /// What a property's colours paint; nil for a property that sets none.
    static func role(of property: String) -> Role? {
        if property.hasPrefix("border") || property.hasPrefix("outline") || property.hasPrefix("column-rule") {
            return .border
        }
        if property == "background" || property == "background-color" || property.hasSuffix("-shadow") {
            return .background
        }
        if property == "color" || property.hasSuffix("-color") { return .text }
        return nil
    }

    /// A value's colour tokens turned; `url(…)`, strings and everything else as they are.
    static func value(_ bytes: [UInt8], as role: Role) -> [UInt8] {
        var out: [UInt8] = []
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                let end = min((bytes[(index + 1)...].firstIndex(of: byte) ?? bytes.count - 1) + 1, bytes.count)
                out.append(contentsOf: bytes[index..<end])
                index = end
                continue
            }
            guard byte == UInt8(ascii: "#") || CSSByte.isLetter(byte) else {
                out.append(byte)
                index += 1
                continue
            }
            var end = index + 1
            while end < bytes.count, CSSByte.isNameByte(bytes[end]) { end += 1 }
            var token = (String(bytes: bytes[index..<end], encoding: .utf8) ?? "")
            let word = token.lowercased()
            if word == "rgb" || word == "rgba" || word == "url", end < bytes.count, bytes[end] == UInt8(ascii: "(") {
                let close = bytes[end...].firstIndex(of: UInt8(ascii: ")")) ?? bytes.count - 1
                end = close + 1
                token = (String(bytes: bytes[index..<end], encoding: .utf8) ?? "")
                if word == "url" {
                    out.append(contentsOf: bytes[index..<end])
                    index = end
                    continue
                }
            }
            out.append(contentsOf: Array((turned(token, as: role) ?? token).utf8))
            index = end
        }
        return out
    }
}

/// The bytes of HTML and CSS as the dark-mode pass reads them: ASCII only.
enum CSSByte {
    static func lower(_ byte: UInt8) -> UInt8 {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte
    }

    static func isLetter(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(lower(byte))
    }

    static func isNameByte(_ byte: UInt8) -> Bool {
        isLetter(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
            || byte == UInt8(ascii: "_")
    }

    static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
    }
}
