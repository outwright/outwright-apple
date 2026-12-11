// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// An address a recipient field holds: the engine's (compose) or a suggested person's (the event
/// editor).
protocol RecipientAddress: Hashable, Sendable {
    var name: String? { get }
    var email: String { get }
    init(name: String?, email: String)
}

extension OutwrightClient.MailAddress: RecipientAddress {}
extension Address: RecipientAddress {}

/// Reads what the owner typed in a recipient field.
enum RecipientParser {
    /// `a@b.example` or `Name <a@b.example>`, with separators and spaces around it trimmed; nil
    /// when it is not one address (no `@`, nothing after it, spaces or control characters inside).
    static func address<A: RecipientAddress>(
        from typed: String, as type: A.Type = OutwrightClient.MailAddress.self
    ) -> A? {
        let trimmed = typed.trimmingCharacters(in: CharacterSet(charactersIn: ",; \t"))
        guard !trimmed.isEmpty, trimmed.count <= 320 else { return nil }
        var name: String?
        var email = trimmed
        if trimmed.hasSuffix(">"), let open = trimmed.lastIndex(of: "<") {
            let given = trimmed[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
            name = given.isEmpty ? nil : given
            email = String(trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)])
        }
        guard let atSign = email.lastIndex(of: "@"), atSign != email.startIndex,
            email.index(after: atSign) != email.endIndex,
            email[email.index(after: atSign)...].contains("."),
            !email.unicodeScalars.contains(where: {
                CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
                    || "<>,;\"".unicodeScalars.contains($0)
            }),
            !(name ?? "").unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return A(name: name, email: email)
    }

    /// Typed or pasted text as addresses: split at commas, semicolons and line breaks. `rest` holds every entry
    /// that is not an address, as typed (trimmed), in order.
    static func split<A: RecipientAddress>(
        _ typed: String, as type: A.Type = OutwrightClient.MailAddress.self
    ) -> (addresses: [A], rest: [String]) {
        var addresses: [A] = []
        var rest: [String] = []
        let pieces = typed.prefix(100_000).split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline })
        for piece in pieces.prefix(1_000) {
            let entry = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entry.isEmpty else { continue }
            if let address = address(from: entry, as: A.self) {
                addresses.append(address)
            } else {
                rest.append(entry)
            }
        }
        return (addresses, rest)
    }
}
