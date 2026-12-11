// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// What is typed in compose's To, Cc and Bcc lines and is not a recipient yet: the addresses in it,
/// whether it is enough to send, what the suggestions are looked up for, and the lines that go with
/// a send.
struct TypedRecipients: Equatable {
    private var text: [ComposeView.Field: String] = [:]

    private static let lines: [ComposeView.Field: RecipientList] = [.to: .to, .cc: .cc, .bcc: .bcc]

    subscript(field: ComposeView.Field) -> String? {
        get { text[field] }
        set { text[field] = newValue }
    }

    /// The addresses typed in the recipient lines.
    var addresses: [MailAddress] {
        [ComposeView.Field.to, .cc, .bcc].flatMap { RecipientParser.split(text[$0] ?? "").addresses }
    }

    /// Send is offered with a recipient, or an address typed in a line that is not one yet.
    func canSend(hasRecipients: Bool) -> Bool {
        hasRecipients || text.values.contains { !RecipientParser.split($0).addresses.isEmpty }
    }

    /// What the suggestions are for: the text of the recipient line in focus; nil outside one, or
    /// with nothing typed.
    func query(in focus: ComposeView.Field?) -> String? {
        guard let focus, Self.lines[focus] != nil else { return nil }
        let typed = (text[focus] ?? "").trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? nil : typed
    }

    /// What is still typed in each recipient line, as a send takes it.
    var recipientLines: [RecipientList: String] {
        var lines: [RecipientList: String] = [:]
        for (field, typed) in text {
            if let list = Self.lines[field] { lines[list] = typed }
        }
        return lines
    }
}
