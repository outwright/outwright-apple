// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// EFF's large word list (7 776 words, CC BY 3.0 US), the dice-number column stripped.
enum WordList {
    private static let cached = Result { try load() }
    private static let cachedSet = Result { Set(try load()) }

    /// The same words as a set, built once.
    static func wordSet() throws(SetupError) -> Set<String> {
        switch cachedSet {
        case .success(let set): return set
        case .failure: throw .malformed
        }
    }

    static func words() throws(SetupError) -> [String] {
        switch cached {
        case .success(let words): return words
        case .failure: throw .malformed
        }
    }

    private static func load() throws -> [String] {
        guard let url = Bundle.module.url(forResource: "eff_large_wordlist", withExtension: "txt") else {
            throw SetupError.malformed
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        var words: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let columns = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard columns.count == 2 else { throw SetupError.malformed }
            words.append(String(columns[1]))
        }
        guard words.count == 7776 else { throw SetupError.malformed }
        return words
    }
}

/// The generated passphrase that protects a setup file: eight words from the list (about 103 bits).
/// Generation skips the four hyphenated words of the list (drop-down, felt-tip, t-shirt, yo-yo),
/// because the hyphen separates the words when typed; 7 772 words remain.
struct Passphrase: Sendable, Equatable {
    static let wordCount = 8
    /// How many words a passphrase had before: six still read as the words.
    static let oldWordCount = 6

    let words: [String]

    /// The words generation draws from: the list without its hyphenated words.
    static func choices() throws(SetupError) -> [String] {
        try WordList.words().filter { !$0.contains("-") }
    }

    static func generate() throws(SetupError) -> Passphrase {
        let list = try choices()
        var generator = SystemRandomNumberGenerator()
        var chosen: [String] = []
        for _ in 0..<wordCount {
            guard let word = list.randomElement(using: &generator) else { throw .malformed }
            chosen.append(word)
        }
        return Passphrase(words: chosen)
    }

    /// Reads what the owner typed: case, spaces and hyphens do not matter; every word must be in the list,
    /// and there are eight of them (six in a file made before).
    init(typed: String) throws(SetupError) {
        let list = try WordList.wordSet()
        let parts = typed.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "-" }).map(String.init)
        guard [Passphrase.wordCount, Passphrase.oldWordCount].contains(parts.count),
              parts.allSatisfy({ list.contains($0) }) else { throw .malformed }
        self.words = parts
    }

    private init(words: [String]) { self.words = words }

    var display: String { words.joined(separator: "-") }
}

/// Printing, `String(reflecting:)` and `dump` show nothing of the words; `display` is for the
/// screen that shows them and the copy button.
extension Passphrase: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "Passphrase(redacted)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
