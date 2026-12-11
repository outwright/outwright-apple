// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// What VoiceOver says for a row of the mail list: everything the row shows, its badges too
/// (unread, flagged, attachment, invitation, the conversation's size), in the given language.
enum RowAccessibility {
    /// The interface's language, which the spoken label follows.
    static var locale: Locale {
        Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
    }

    static func label(_ row: MailRow, time: String, locale: Locale) -> String {
        var parts: [String] = []
        if row.unread {
            parts.append(L10n.string("Unread (row)", locale: locale))
        }
        parts.append(row.senderName)
        parts.append(row.subject.isEmpty ? L10n.string("(No subject)", locale: locale) : row.subject)
        parts.append(time)
        if row.flagged {
            parts.append(L10n.string("Flagged (row)", locale: locale))
        }
        if row.protected {
            parts.append(L10n.string("Encrypted (row)", locale: locale))
        }
        if row.hasAttachments {
            parts.append(L10n.string("Has attachment (row)", locale: locale))
        }
        if row.invitation {
            parts.append(L10n.string("Invitation (row)", locale: locale))
        }
        if row.threadCount > 1 {
            let format = L10n.string("%lld messages (row)", locale: locale)
            parts.append(String(format: format, locale: locale, Int64(row.threadCount)))
        }
        if let notSent = row.notSent {
            parts.append(notSent.reason(from: row.from.email))
        }
        let preview = row.shownPreview(locale: locale)
        if !preview.isEmpty {
            parts.append(preview)
        }
        return parts.joined(separator: ", ")
    }
}
