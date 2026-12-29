// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// Recipients as text on the pasteboard and back: `Name <address>`, comma-separated, as every mail
/// program writes them. A name keeps none of the characters that would split the list.
enum RecipientClipboard {
    static func text<A: RecipientAddress>(_ recipients: [A]) -> String {
        recipients.map { recipient in
            let name = String((recipient.name ?? "").map { $0 == "," || $0 == ";" || $0 == "<" || $0 == ">"
                || $0 == "\"" || $0.isNewline || $0 == "\t" ? " " : $0 })
                .split(separator: " ").joined(separator: " ")
            return name.isEmpty ? recipient.email : "\(name) <\(recipient.email)>"
        }.joined(separator: ", ")
    }

    /// The addresses in pasted text; what isn't one is left out.
    static func recipients<A: RecipientAddress>(from text: String, as type: A.Type) -> [A] {
        RecipientParser.split(text, as: A.self).addresses
    }
}
