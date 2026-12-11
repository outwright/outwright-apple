// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

extension String {
    /// The marks and overrides that set the direction of the text around them (Unicode's bidi
    /// controls): a sender's name, subject or file name shown without them cannot make
    /// "invoice‮fdp.exe" read as "invoiceexe.pdf".
    static let bidiControls: Set<Unicode.Scalar> = [
        "\u{061C}", "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
        "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}"
    ]

    /// The text without any bidi control.
    var withoutBidiControls: String {
        guard unicodeScalars.contains(where: { Self.bidiControls.contains($0) }) else { return self }
        var kept = String.UnicodeScalarView()
        for scalar in unicodeScalars where !Self.bidiControls.contains(scalar) { kept.append(scalar) }
        return String(kept)
    }
}

extension MailPart {
    /// The attachment's name as the message shows it, nothing in it turning the text around it.
    var shownName: String { name.withoutBidiControls }
}

extension RecipientAddress {
    /// What a recipient's chip shows: the name, unless it is blank or itself looks like an address
    /// (one that could pass for another), then the address.
    var chipText: String {
        guard let name = name?.trimmingCharacters(in: .whitespaces).withoutBidiControls, !name.isEmpty,
            !name.contains("@")
        else { return email }
        return name
    }
}
