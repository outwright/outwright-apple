// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
public import Foundation
public import OutwrightClient

/// Edit › Copy on the Mac's lists: the chosen rows as plain text, one per line. A message is its
/// sender, subject and date, tab-separated, never its text; a contact is its name and first address.
public enum MacListCopy {
    public static func text(_ rows: [MailRow]) -> String {
        rows.map { row in
            [address(row.from.name, row.from.email), clean(row.subject), date(row.date)].joined(separator: "\t")
        }.joined(separator: "\n")
    }

    public static func text(_ contacts: [ContactRow]) -> String {
        contacts.map { contact in
            let email = contact.details.emails.first?.value ?? ""
            return email.isEmpty ? clean(contact.name) : address(contact.name, email)
        }.joined(separator: "\n")
    }

    /// What a copy command hands the pasteboard: nothing while nothing is chosen.
    public static func items(_ text: String) -> [NSItemProvider] {
        text.isEmpty ? [] : [NSItemProvider(object: text as NSString)]
    }

    private static func address(_ name: String?, _ email: String) -> String {
        let name = clean(name ?? "")
        let email = clean(email)
        return name.isEmpty ? email : "\(name) <\(email)>"
    }

    /// A line break or tab inside a field would split its line or its columns.
    private static func clean(_ text: String) -> String {
        String(text.map { $0.isNewline || $0 == "\t" ? " " : $0 })
    }

    private static func date(_ date: Date) -> String {
        date.formatted(date: .numeric, time: .shortened)
    }
}
#endif
