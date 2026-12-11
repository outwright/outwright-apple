// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// Typing the passphrase: suggestions from the engine's word list (`setup.words`).
extension SetupModel {
    /// Words of the list that begin with the word being typed (the last one, until a space).
    func suggestions(for typed: String) async -> [String] {
        // Only words of the list are suggested, so not while the owner types text of their own with
        // capitals, digits or marks in it.
        guard typed.allSatisfy({ ($0.isLetter && $0.isLowercase) || $0.isWhitespace || $0 == "-" }),
            let last = typed.last, !last.isWhitespace, last != "-",
            let word = typed.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "-" }).last
        else { return [] }
        let found = (try? await client.passphraseWords(prefix: String(word))) ?? []
        // A word typed in full needs no suggestion of itself alone.
        return found == [String(word)] ? [] : found
    }

    /// What was typed, its last word replaced by a suggestion, ready for the next word.
    static func completing(_ typed: String, with word: String) -> String {
        var kept = typed
        while let last = kept.last, !last.isWhitespace, last != "-" { kept.removeLast() }
        return kept + word + " "
    }
}
