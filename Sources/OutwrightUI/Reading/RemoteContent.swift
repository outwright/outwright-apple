// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Whether a message would fetch something from the web if allowed to: an `http:`/`https:`
/// address (with one slash or two, as browsers accept both) or a scheme-relative `//host` in a
/// picture attribute, any `srcset` candidate, or a CSS `url()`. Case does not matter.
public enum RemoteContent {
    private static let remote = #"(https?:|//)"#
    private static let attribute = #"(?i)\b(src|background|poster|lowsrc|dynsrc)\s*=\s*["']?\s*"# + remote
    private static let cssURL = #"(?i)url\(\s*["']?\s*"# + remote
    private static let srcset = #"(?i)\bsrcset\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#

    public static func mentionsRemote(_ html: String) -> Bool {
        if html.range(of: attribute, options: .regularExpression) != nil { return true }
        if html.range(of: cssURL, options: .regularExpression) != nil { return true }
        var rest = html[...]
        for _ in 0..<1_000 {
            guard let found = rest.range(of: srcset, options: .regularExpression) else { return false }
            if srcsetIsRemote(rest[found]) { return true }
            rest = rest[found.upperBound...]
        }
        return false
    }

    /// Every candidate of a `srcset="…"` attribute, by its address.
    private static func srcsetIsRemote(_ attribute: Substring) -> Bool {
        guard let equals = attribute.firstIndex(of: "=") else { return false }
        let value = attribute[attribute.index(after: equals)...]
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t\r\n"))
        return value.split(separator: ",").contains { candidate in
            let address = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return address.hasPrefix("http:") || address.hasPrefix("https:") || address.hasPrefix("//")
        }
    }
}
