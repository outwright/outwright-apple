// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Filter: all mail, unread, flagged or with attachments; and Mark all read for the folder in view.
struct FilterMenu: View {
    @Binding var filter: MailListFilter
    var markAllRead: () -> Void = {}

    var body: some View {
        Menu {
            Picker(selection: $filter) {
                ModuleLabel("All", systemImage: Icons.mail).tag(MailListFilter.all)
                ModuleLabel("Unread", systemImage: Icons.unread).tag(MailListFilter.unread)
                ModuleLabel("Flagged", systemImage: Icons.flagOutline).tag(MailListFilter.flagged)
                ModuleLabel("Has attachments", systemImage: Icons.attachment).tag(MailListFilter.attachments)
            } label: {
                Text(ui: "Filter")
            }
            Divider()
            Button(action: markAllRead) {
                ModuleLabel("Mark all as read", systemImage: Icons.markRead)
            }
            .accessibilityIdentifier("inbox.markAllRead")
        } label: {
            // An active filter names itself, so a list it narrows is never mistaken for missing mail.
            HStack(spacing: 6) {
                Image(systemName: filter == .all ? Icons.filter : Icons.filterActive)
                Text(ui: Self.title(filter))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(filter == .all ? Theme.headerText : Theme.accent)
            .padding(.horizontal, filter == .all ? 0 : 10)
            .padding(.vertical, filter == .all ? 0 : 4)
            .background(filter == .all ? Color.clear : Theme.accentSoft, in: Capsule())
        }
    }

    static func title(_ filter: MailListFilter) -> LocalizedStringKey {
        switch filter {
        case .all: "Filter"
        case .unread: "Unread"
        case .flagged: "Flagged"
        case .attachments: "Has attachments"
        }
    }
}
