// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Finding the people the owner knows (the engine's `mail.people`) by what is typed.
enum PeopleIndex {
    /// Whether every word of `query` starts a word of the name or the address (ignoring case and
    /// accents): "anna s" finds Anna Svensson. Bounded: at most 8 words of the query are looked at.
    static func matches(name: String?, email: String, _ query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .anchored]
        let wanted = query.split(whereSeparator: \.isWhitespace).prefix(8)
        guard !wanted.isEmpty else { return false }
        let words = [Substring(email)] + (name ?? "").split { $0.isWhitespace || $0 == "," || $0 == "-" }
        return wanted.allSatisfy { part in
            words.contains { $0.range(of: part, options: options) != nil }
        }
    }
}
