// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Renames attributes (`autofocus`, `contenteditable`), wherever a tag carries them, reading the HTML
/// as its tokenizer does: a tag opens at `<` and an ASCII letter (or `</` and one); its attribute names
/// run to whitespace, `/`, `>` or `=`; a value is quoted (to its closing quote) or not (to whitespace
/// or `>`); comments (to `-->` or `--!>`) and the text of `script`, `style`, `textarea`, `title` and
/// their like are passed over. Once a message has `svg`, `math`, `select`, `template`, a column group
/// or `noembed` (after which those elements may be ordinary ones or ignored, depending on the browser's
/// tree, not on the text) no element's content is passed over again, and a `<![CDATA[` is never text.
/// Where the reading is unsure it renames rather than leaves: the attribute never survives, at worst a
/// word in odd markup changes. The page's own pass after layout (`ReadingConfiguration.unfocusScript`)
/// is the second layer. Linear: every scalar is looked at a bounded number of times.
struct AttributeRenamer {
    let html: [Unicode.Scalar]
    /// The attribute names renamed, lowercase.
    let names: [[Unicode.Scalar]]
    /// The page as rewritten so far. An array, not a `String.UnicodeScalarView`: appending one scalar
    /// at a time to the view grows with the square of the length.
    private var out: [Unicode.Scalar] = []
    private var index = 0
    /// The message has had `svg`, `math` or `select`: no element's content is taken for text after.
    private var untrusted = false
    /// How many times a scalar of the message has been looked at: the work the pass did, which a test
    /// holds to a bound per scalar.
    private let looked = LookCount()
    var looks: Int { looked.value }

    /// Elements whose content is text, up to their end tag (`plaintext` to the end of the message).
    private static let textElements: Set<String> = [
        "script", "style", "textarea", "title", "xmp", "iframe", "noframes", "plaintext"
    ]

    init(html: [Unicode.Scalar], names: [String]) {
        self.html = html
        self.names = names.map { Array($0.unicodeScalars) }
        out.reserveCapacity(html.count + 16)
    }

    mutating func run() -> String {
        while index < html.count {
            guard here == "<" else {
                emit()
                continue
            }
            if starts(with: "<!--") {
                comment()
            } else if let next = at(index + 1), next == "!" || next == "?" {
                copy(through: ">")
            } else if let next = at(index + 1),
                isASCIILetter(next) || (next == "/" && at(index + 2).map(isASCIILetter) == true) {
                tag()
            } else {
                emit()
            }
        }
        return String(String.UnicodeScalarView(out))
    }

    private func at(_ position: Int) -> Unicode.Scalar? {
        looked.value &+= 1
        return position < html.count ? html[position] : nil
    }

    /// The scalar at the current place, which is inside the message.
    private var here: Unicode.Scalar {
        looked.value &+= 1
        return html[index]
    }

    private func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z")
    }

    private func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "\u{0C}"
    }

    /// `scalar` with an ASCII capital made small; every other scalar as it is.
    private func folded(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        guard scalar >= "A", scalar <= "Z", let small = Unicode.Scalar(scalar.value + 32) else { return scalar }
        return small
    }

    /// Whether `text` (lowercase ASCII) stands at the current place, in any ASCII case.
    private func starts(with text: String) -> Bool {
        var position = index
        for scalar in text.unicodeScalars {
            guard let here = at(position), folded(here) == scalar else { return false }
            position += 1
        }
        return true
    }

    private mutating func emit() {
        out.append(here)
        index += 1
    }

    /// Copies up to and with `end`, or to the end of the text.
    private mutating func copy(through end: String) {
        let length = end.unicodeScalars.count
        while index < html.count {
            if starts(with: end) {
                for _ in 0..<length { emit() }
                return
            }
            emit()
        }
    }

    /// A comment, from `<!--` to `-->` or `--!>` (or the `>` of `<!-->` and `<!--->`).
    private mutating func comment() {
        for _ in 0..<4 { emit() }
        if starts(with: ">") {
            emit()
            return
        }
        if starts(with: "->") {
            emit()
            emit()
            return
        }
        while index < html.count {
            if starts(with: "-->") {
                for _ in 0..<3 { emit() }
                return
            }
            if starts(with: "--!>") {
                for _ in 0..<4 { emit() }
                return
            }
            emit()
        }
    }

    /// One tag, from its `<` to its `>`.
    private mutating func tag() {
        emit()
        let closing = here == "/"
        if closing { emit() }
        var tagName = String.UnicodeScalarView()
        while let scalar = at(index), !isSpace(scalar), scalar != "/", scalar != ">" {
            if tagName.count < 16 { tagName.append(folded(scalar)) }
            emit()
        }
        let element = String(tagName)
        while let scalar = at(index) {
            if scalar == ">" {
                emit()
                entered(element, closing: closing)
                return
            }
            if isSpace(scalar) || scalar == "/" {
                emit()
            } else {
                attribute()
            }
        }
    }

    /// What a whole tag changes: `svg`, `math`, `select`, `template`, a column group or `noembed` ends
    /// the trust in text elements, and an
    /// element whose content is text is passed over while it lasts.
    private mutating func entered(_ element: String, closing: Bool) {
        if ["svg", "math", "select", "template", "col", "colgroup", "noembed"].contains(element) {
            untrusted = true
        } else if !closing, !untrusted, Self.textElements.contains(element) {
            text(of: element)
        }
    }

    /// One attribute: its name (renamed when it is the one), then its value if it has one.
    private mutating func attribute() {
        var attributeName = String.UnicodeScalarView()
        // A name's first character may be `=`; after it a name runs to its end.
        attributeName.append(here)
        index += 1
        while let scalar = at(index), !isSpace(scalar), scalar != "/", scalar != ">", scalar != "=" {
            attributeName.append(scalar)
            index += 1
        }
        if names.contains(where: { name in
            attributeName.count == name.count && zip(attributeName, name).allSatisfy { folded($0) == $1 }
        }) {
            out.append(contentsOf: "x-".unicodeScalars)
        }
        out.append(contentsOf: attributeName)
        value()
    }

    /// An attribute's value, if `=` follows its name: quoted to its closing quote, or not to
    /// whitespace or `>`.
    private mutating func value() {
        var look = index
        while let scalar = at(look), isSpace(scalar) { look += 1 }
        guard at(look) == "=" else { return }
        while index <= look { emit() }
        while let scalar = at(index), isSpace(scalar) { emit() }
        guard let first = at(index) else { return }
        if first == "\"" || first == "'" {
            emit()
            while let scalar = at(index) {
                emit()
                if scalar == first { return }
            }
        } else {
            while let scalar = at(index), !isSpace(scalar), scalar != ">" { emit() }
        }
    }

    /// The text of an element whose content is text, up to its end tag; `plaintext` has none.
    private mutating func text(of element: String) {
        guard element != "plaintext" else {
            while index < html.count { emit() }
            return
        }
        let end = "</" + element
        let length = end.unicodeScalars.count
        while index < html.count {
            if here == "<", starts(with: end),
                at(index + length).map({ isSpace($0) || $0 == ">" || $0 == "/" }) != false {
                return
            }
            emit()
        }
    }
}

/// A count `AttributeRenamer` keeps while it passes over a message.
private final class LookCount {
    var value = 0
}
