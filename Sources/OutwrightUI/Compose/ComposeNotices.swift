// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// The notes above the text of a message being written, each with its divider below.
struct ComposeNotices: View {
    let model: ComposeModel
    /// The addresses typed in the recipient lines that are not yet recipients.
    let typed: [MailAddress]
    let setUp: (() -> Void)?

    var body: some View {
        if let gone = model.fromGone {
            FromGoneRow(address: gone)
            Divider()
        }
        if model.originalNotQuoted {
            NotQuotedRow()
            Divider()
        }
        if model.signatureNotChanged {
            SignatureNotChangedRow()
            Divider()
        }
        if let note = model.protectionNote(typed: typed) {
            ProtectionNoteRow(note: note, setUp: setUp)
            Divider()
        }
        if let notice = model.protection?.notice, !model.hasCalendar {
            ProtectionNoticeRow(text: notice)
            Divider()
        }
    }
}
