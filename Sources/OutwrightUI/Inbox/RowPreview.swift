// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

extension MailRow {
    /// The preview as the lists show it: a protected message not opened, with no preview, says so
    /// in the owner's language.
    func shownPreview(locale: Locale? = nil) -> String {
        guard self.protected, !decrypted, preview.isEmpty else { return preview }
        return locale.map { L10n.string("Encrypted message", locale: $0) } ?? L10n.string("Encrypted message")
    }

    /// The sender as a row names them: the name, else the address, with nothing in it that turns
    /// the text around it.
    var senderName: String {
        (from.name.flatMap { $0.isEmpty ? nil : $0 } ?? from.email).withoutBidiControls
    }

    /// The subject as a row shows it: nothing in it turns the text around it.
    var shownSubject: String { subject.withoutBidiControls }
}

extension NotSentReason {
    /// Why a draft wasn't sent, in the interface's language. Never the server's text. `from` is
    /// the address the draft goes out from, named when that address is why.
    func reason(from: String = "") -> String {
        switch self {
        case .recipientRefused: L10n.string("Not sent: the server refused a recipient.")
        case .messageRefused, .draftUnreadable, .unknown: L10n.string("Not sent: the server refused the message.")
        case .invalidRecipient: L10n.string("Not sent: a recipient is not an email address.")
        case .addressNeedsSMTPUTF8:
            L10n.string("Not sent: the server takes no address with letters such as å, ä or ö before the @.")
        case .protectionUnavailable: L10n.string("Not sent: the protection this message asks for is not available.")
        case .protectionKeyMissing: L10n.string("Not sent: a recipient's key is missing.")
        case .protectedTooLarge, .protectedBcc, .maybeSent, .submissionOff, .submissionNotGranted: graphReason
        case .senderUnknown where from.isEmpty: L10n.string("Not sent: the account no longer sends from this address.")
        case .senderUnknown: String(format: L10n.string("Not sent: the account no longer sends from %@."), from)
        }
    }

    /// The reasons only a Microsoft account's sends (over Graph) give; the others, which `reason`
    /// tells itself, are the server's refusal.
    private var graphReason: String {
        switch self {
        case .protectedTooLarge: L10n.string("Not sent: too large to send encrypted or signed from this account.")
        case .protectedBcc: L10n.string("Not sent: encrypted mail can't be sent to Bcc from this account.")
        case .maybeSent:
            L10n.string("Maybe sent: the server never confirmed it. Check Sent Items before you send it again.")
        case .submissionOff:
            L10n.string("Not sent: too large to send encrypted or signed unless SMTP is turned on for this account. "
                + "Turn on SMTP for it, then send it again.")
        case .submissionNotGranted:
            L10n.string("Not sent: sign in to this account again to send large encrypted or signed mail.")
        case .recipientRefused, .messageRefused, .draftUnreadable, .unknown, .invalidRecipient, .addressNeedsSMTPUTF8,
             .protectionUnavailable, .protectionKeyMissing, .senderUnknown:
            L10n.string("Not sent: the server refused the message.")
        }
    }
}
