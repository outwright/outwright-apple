// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A colour as CSS writes it: hex, `rgb()`/`rgba()`, or one of the common names.
struct RGBA: Equatable {
    var red: Double, green: Double, blue: Double, alpha: Double

    static let names: [String: UInt32] = [
        "black": 0x000000, "white": 0xffffff, "red": 0xff0000, "green": 0x008000, "blue": 0x0000ff,
        "yellow": 0xffff00, "gray": 0x808080, "grey": 0x808080, "silver": 0xc0c0c0, "maroon": 0x800000,
        "navy": 0x000080, "purple": 0x800080, "teal": 0x008080, "olive": 0x808000, "lime": 0x00ff00,
        "aqua": 0x00ffff, "cyan": 0x00ffff, "fuchsia": 0xff00ff, "magenta": 0xff00ff, "orange": 0xffa500,
        "darkgray": 0xa9a9a9, "darkgrey": 0xa9a9a9, "lightgray": 0xd3d3d3, "lightgrey": 0xd3d3d3,
        "dimgray": 0x696969, "dimgrey": 0x696969, "whitesmoke": 0xf5f5f5, "gainsboro": 0xdcdcdc,
        "darkblue": 0x00008b, "darkred": 0x8b0000, "darkgreen": 0x006400
    ]

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255)
    }

    init?(_ token: String) {
        let text = token.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasPrefix("#") {
            let digits = Array(text.dropFirst())
            guard [3, 4, 6, 8].contains(digits.count), digits.allSatisfy(\.isHexDigit) else { return nil }
            let short = digits.count <= 4
            let parts: [Double] = stride(from: 0, to: digits.count, by: short ? 1 : 2).map { start in
                let pair = short ? String([digits[start], digits[start]]) : String(digits[start..<(start + 2)])
                return Double(Int(pair, radix: 16) ?? 0) / 255
            }
            guard parts.count >= 3 else { return nil }
            self.init(red: parts[0], green: parts[1], blue: parts[2], alpha: parts.count > 3 ? parts[3] : 1)
        } else if text.hasPrefix("rgb"), let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")"),
            open < close {
            let inside = text[text.index(after: open)..<close]
            let parts = inside.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).map(String.init)
            guard parts.count == 3 || parts.count == 4 else { return nil }
            func channel(_ part: String, scale: Double) -> Double? {
                if part.hasSuffix("%") { return Double(part.dropLast()).map { $0 / 100 } }
                return Double(part).map { $0 / scale }
            }
            guard let red = channel(parts[0], scale: 255), let green = channel(parts[1], scale: 255),
                let blue = channel(parts[2], scale: 255) else { return nil }
            let alpha = parts.count == 4 ? channel(parts[3], scale: 1) : 1
            guard let alpha else { return nil }
            self.init(red: red, green: green, blue: blue, alpha: alpha)
        } else if let value = Self.names[text] {
            self.init(
                red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
                blue: Double(value & 0xff) / 255)
        } else {
            return nil
        }
        guard [red, green, blue, alpha].allSatisfy(\.isFinite) else { return nil }
        red = min(max(red, 0), 1)
        green = min(max(green, 0), 1)
        blue = min(max(blue, 0), 1)
        alpha = min(max(alpha, 0), 1)
    }

    /// As CSS: `rgba()` when the original was `rgb`-written or not opaque, hex otherwise.
    func css(like original: String) -> String {
        func byte(_ value: Double) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        if original.lowercased().hasPrefix("rgb") || alpha < 1 {
            return "rgba(\(byte(red)), \(byte(green)), \(byte(blue)), \(alpha))"
        }
        return String(format: "#%02x%02x%02x", byte(red), byte(green), byte(blue))
    }
}
