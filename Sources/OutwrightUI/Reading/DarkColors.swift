// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// A message's HTML with its colours turned for dark mode: each colour it sets keeps its hue and is
/// moved by what it paints (`DarkColorMapping`), backgrounds into a dark range and text into a light
/// one, so any text it sets reads on any background it sets.
/// Only colours change, and only where colours are written (a `style` attribute, the declarations
/// of a `<style>` element, the `color`, `bgcolor`, `text`, `link`, `vlink` and `alink` attributes);
/// text, selectors, addresses and pictures stay as they are. One linear pass over the bytes.
enum DarkColors {
    static func adapt(_ html: String) -> String {
        var scanner = Scanner(Array(html.utf8))
        scanner.run()
        return String(bytes: scanner.out, encoding: .utf8) ?? html
    }

    /// The colours a message is turned around: the app's own background and text in dark mode.
    static let poles = (background: RGBA(hex: Theme.darkBackground), text: RGBA(hex: Theme.darkText))

    /// What a colour paints, which decides where it lands in dark mode.
    enum Role { case text, background, border }

    /// The colour turned for dark mode as what it paints; nil when it is no colour we know.
    /// It keeps the form it was written in when that is hex or `rgb`, and is hex otherwise.
    static func turned(_ token: String, as role: Role) -> String? {
        guard let color = RGBA(token) else { return nil }
        return mapped(color, as: role).css(like: token)
    }

    private static let colorAttributes: [String: Role] = [
        "color": .text, "text": .text, "link": .text, "vlink": .text, "alink": .text, "bgcolor": .background
    ]

    private struct Scanner {
        let bytes: [UInt8]
        var index = 0
        var out: [UInt8] = []

        init(_ bytes: [UInt8]) {
            self.bytes = bytes
            out.reserveCapacity(bytes.count)
        }

        func at(_ position: Int) -> UInt8? {
            bytes.indices.contains(position) ? bytes[position] : nil
        }

        func startsWith(_ text: String, at position: Int) -> Bool {
            for (offset, byte) in text.utf8.enumerated() {
                guard let found = at(position + offset), CSSByte.lower(found) == byte else { return false }
            }
            return true
        }

        mutating func copy(upTo end: Int) {
            let end = min(end, bytes.count)
            if index < end {
                out.append(contentsOf: bytes[index..<end])
                index = end
            }
        }

        /// The first position at or after `from` where `text` (lowercase) starts, or the end.
        func find(_ text: String, from: Int) -> Int {
            var position = from
            while position < bytes.count {
                if startsWith(text, at: position) { return position }
                position += 1
            }
            return bytes.count
        }

        mutating func run() {
            while index < bytes.count {
                guard let next = bytes[index...].firstIndex(of: UInt8(ascii: "<")) else {
                    copy(upTo: bytes.count)
                    return
                }
                copy(upTo: next)
                if startsWith("<!--", at: index) {
                    let close = find("-->", from: index + 4)
                    copy(upTo: close + 3)
                } else if let letter = at(index + 1), CSSByte.isLetter(letter) {
                    tag()
                } else {
                    copy(upTo: index + 1)
                }
            }
        }

        /// An opening tag (or a closing one, copied as it is): its colour attributes and style turned,
        /// and a `<style>` element's sheet after it.
        mutating func tag() {
            copy(upTo: index + 1)
            var nameEnd = index
            while let byte = at(nameEnd), CSSByte.isNameByte(byte) { nameEnd += 1 }
            let name = (String(bytes: bytes[index..<nameEnd].map(CSSByte.lower), encoding: .utf8) ?? "")
            copy(upTo: nameEnd)
            attributes()
            if name == "style" {
                let close = find("</style", from: index)
                let sheet = Array(bytes[min(index, close)..<close])
                out.append(contentsOf: DarkColors.sheet(sheet))
                index = close
            }
        }

        mutating func attributes() {
            while let byte = at(index) {
                if byte == UInt8(ascii: ">") {
                    copy(upTo: index + 1)
                    return
                }
                guard CSSByte.isNameByte(byte) else {
                    copy(upTo: index + 1)
                    continue
                }
                var nameEnd = index
                while let next = at(nameEnd), CSSByte.isNameByte(next) { nameEnd += 1 }
                let name = (String(bytes: bytes[index..<nameEnd].map(CSSByte.lower), encoding: .utf8) ?? "")
                copy(upTo: nameEnd)
                while let next = at(index), CSSByte.isSpace(next) { copy(upTo: index + 1) }
                guard at(index) == UInt8(ascii: "=") else { continue }
                copy(upTo: index + 1)
                while let next = at(index), CSSByte.isSpace(next) { copy(upTo: index + 1) }
                let value: [UInt8]
                if let quote = at(index), quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                    copy(upTo: index + 1)
                    let end = bytes[index...].firstIndex(of: quote) ?? bytes.count
                    value = Array(bytes[index..<end])
                    index = end
                    out.append(contentsOf: turn(value, attribute: name))
                    copy(upTo: index + 1)
                } else {
                    var end = index
                    while let next = at(end), !CSSByte.isSpace(next), next != UInt8(ascii: ">") { end += 1 }
                    value = Array(bytes[index..<end])
                    index = end
                    out.append(contentsOf: turn(value, attribute: name))
                }
            }
        }

        func turn(_ value: [UInt8], attribute: String) -> [UInt8] {
            if attribute == "style" { return DarkColors.declarations(value) }
            if let role = DarkColors.colorAttributes[attribute] {
                let text = (String(bytes: value, encoding: .utf8) ?? "")
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                // An attribute colour may be written without its #.
                if let turned = DarkColors.turned(trimmed, as: role) ?? DarkColors.turned("#" + trimmed, as: role) {
                    return Array(turned.utf8)
                }
            }
            return value
        }
    }
}
