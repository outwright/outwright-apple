// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The formats of the formatting bar beyond the toggles: each names the form the editing script
/// writes and reads back what the selection declares. What the page declares is hostile content: a
/// value that is not one of these is the bar's default, never shown.

/// A paragraph's style: Normal text is the `div` the engine writes paragraphs as.
enum TextStyle: String, CaseIterable, Sendable {
    case normal, heading1, heading2, heading3

    /// The block element written.
    var block: String {
        switch self {
        case .normal: "div"
        case .heading1: "h1"
        case .heading2: "h2"
        case .heading3: "h3"
        }
    }

    /// The style of a block element as the script names it; nil for any other (a mix of blocks, a
    /// list item, a `pre`).
    init?(block: String) {
        switch block {
        case "div", "p": self = .normal
        case "h1": self = .heading1
        case "h2": self = .heading2
        case "h3": self = .heading3
        default: return nil
        }
    }
}

/// The fonts offered: ones the iPhone shows and almost every recipient has, each written with
/// fallbacks.
enum EditorFont: String, CaseIterable, Sendable {
    case arial, helvetica, georgia, timesNewRoman, verdana, trebuchet, courierNew

    var name: String {
        switch self {
        case .arial: "Arial"
        case .helvetica: "Helvetica"
        case .georgia: "Georgia"
        case .timesNewRoman: "Times New Roman"
        case .verdana: "Verdana"
        case .trebuchet: "Trebuchet MS"
        case .courierNew: "Courier New"
        }
    }

    /// The `font-family` written.
    var stack: String {
        switch self {
        case .arial: "Arial, Helvetica, sans-serif"
        case .helvetica: "Helvetica, Arial, sans-serif"
        case .georgia: "Georgia, serif"
        case .timesNewRoman: "'Times New Roman', Times, serif"
        case .verdana: "Verdana, Geneva, sans-serif"
        case .trebuchet: "'Trebuchet MS', Helvetica, sans-serif"
        case .courierNew: "'Courier New', Courier, monospace"
        }
    }

    /// The font a declared `font-family` starts with; nil when it is none of these.
    init?(declared: String) {
        guard declared.count <= EditorFormats.longest,
            let first = declared.split(separator: ",", maxSplits: 1).first
        else { return nil }
        let family = first.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ").union(.whitespaces))
        guard let font = Self.allCases.first(where: { $0.name.caseInsensitiveCompare(family) == .orderedSame })
        else { return nil }
        self = font
    }
}

/// The sizes offered, as Gmail names them; each is a WebKit `fontSize` step, written as a CSS size word.
enum TextSize: String, CaseIterable, Sendable {
    case small, normal, large, huge

    /// The WebKit `fontSize` value applied.
    var step: String {
        switch self {
        case .small: "2"
        case .normal: "3"
        case .large: "5"
        case .huge: "6"
        }
    }

    var bigger: TextSize? {
        let all = Self.allCases
        return all.firstIndex(of: self).flatMap { all.indices.contains($0 + 1) ? all[$0 + 1] : nil }
    }

    var smaller: TextSize? {
        Self.allCases.firstIndex(of: self).flatMap { $0 > 0 ? Self.allCases[$0 - 1] : nil }
    }

    /// The size a declared `font-size` is; Normal for any other.
    init(declared: String) {
        switch declared.trimmingCharacters(in: .whitespaces).lowercased() {
        case "small", "2": self = .small
        case "x-large", "5": self = .large
        case "xx-large", "6": self = .huge
        default: self = .normal
        }
    }
}

/// The colours offered, each readable on white and on a dark background; no black or dark grey
/// (Automatic is black, and follows a reader's dark mode). The grey is a slate one: a paste drops a
/// colour with no hue as the appearance of the app it came from.
enum TextColour: String, CaseIterable, Sendable {
    case grey, red, orange, yellow, green, blue, purple, pink

    var hex: String {
        switch self {
        case .grey: "#6B7A8F"
        case .red: "#C00000"
        case .orange: "#D35400"
        case .yellow: "#B8860B"
        case .green: "#2E7D32"
        case .blue: "#1F5FBF"
        case .purple: "#7030A0"
        case .pink: "#C2185B"
        }
    }

    /// The colour as red, green and blue.
    var components: [Int] {
        let digits = Array(hex.dropFirst())
        return stride(from: 0, to: 6, by: 2).map { Int(String(digits[$0...$0 + 1]), radix: 16) ?? -1 }
    }

    /// The swatch a declared `color` (`rgb(r, g, b)` or `#rrggbb`) is; nil (Automatic) for any other.
    init?(declared: String) {
        guard declared.count <= EditorFormats.longest,
            let components = Self.components(of: declared.trimmingCharacters(in: .whitespaces).lowercased()),
            let colour = Self.allCases.first(where: { $0.components == components })
        else { return nil }
        self = colour
    }

    private static func components(of value: String) -> [Int]? {
        if value.hasPrefix("#") {
            let digits = Array(value.dropFirst())
            guard digits.count == 6 else { return nil }
            let parts = stride(from: 0, to: 6, by: 2).compactMap { Int(String(digits[$0...$0 + 1]), radix: 16) }
            return parts.count == 3 ? parts : nil
        }
        guard value.hasPrefix("rgb("), value.hasSuffix(")") else { return nil }
        let inside = value.dropFirst("rgb(".count).dropLast()
        let parts = inside.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return parts.count == 3 && inside.split(separator: ",").count == 3 ? parts : nil
    }
}

/// A paragraph's alignment (SwiftUI has a `TextAlignment` of its own).
enum EditorAlignment: String, CaseIterable, Sendable {
    case left, centre, right

    /// The value the script takes: `justifyLeft`, `justifyCenter` or `justifyRight`.
    var wire: String {
        switch self {
        case .left: "left"
        case .centre: "center"
        case .right: "right"
        }
    }

    /// The alignment a computed `text-align` is; left for any other.
    init(declared: String) {
        switch declared {
        case "center", "-webkit-center": self = .centre
        case "right", "-webkit-right", "end": self = .right
        default: self = .left
        }
    }
}

enum EditorFormats {
    /// The longest declared value read; a longer one is no value of ours.
    static let longest = 200
}
