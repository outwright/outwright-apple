// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import AppKit
import OutwrightClient
import SwiftUI

/// One conversation in the Mac list: the shared row, dense as a desktop list is (the sender, the
/// subject with its time, and one line of preview). A conversation of several messages has a
/// chevron that lists them under it; under the pointer the row offers Flag, Archive and Delete
/// where its badges stand.
struct MacMessageRow: View, Equatable {
    let row: MailRow
    let label: String
    /// The account's colour, shown when several accounts are listed together.
    var accountColor: Color?
    /// The conversation is listed open under the row; nil for one message, which has no chevron.
    let expanded: Bool?
    let toggle: () -> Void
    /// Whether the row's folder is a Drafts or a Junk folder, which decides what its commands may do.
    let folder: MacRowFolder
    /// Doing one of the row's commands.
    let perform: (MailCommand) -> Void
    @State private var hovering = false

    /// The same row when it shows the same: the closures act on the same row, so they are left out.
    nonisolated static func == (lhs: MacMessageRow, rhs: MacMessageRow) -> Bool {
        lhs.row == rhs.row && lhs.label == rhs.label && lhs.accountColor == rhs.accountColor
            && lhs.expanded == rhs.expanded && lhs.folder == rhs.folder
    }

    /// A row's height: its three lines (the sender in the body's font, the subject and the preview in
    /// the callout's) and its padding, from the system's fonts, worked out once.
    static let height: CGFloat = {
        let lines = NSLayoutManager()
        let body = lines.defaultLineHeight(for: NSFont.preferredFont(forTextStyle: .body))
        let callout = lines.defaultLineHeight(for: NSFont.preferredFont(forTextStyle: .callout))
        return (max(body + 1 + callout + 1 + callout, 34) + 6).rounded(.up)
    }()

    var body: some View {
        let target = target
        MessageRowContent(
            row: row, label: label, style: .dense, rowHeight: Self.height, accountColor: accountColor,
            lead: { chevron },
            badges: {
                // The buttons only under the pointer: a row out from under it has none to lay out.
                if hovering {
                    hoverActions(target)
                } else {
                    HStack(spacing: 6) { RowBadges(row: row) }
                }
            })
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .accessibilityActions { accessibilityActions(target) }
    }

    /// The chevron's column, kept when there is none so every avatar lines up.
    @ViewBuilder private var chevron: some View {
        if let expanded {
            Button(action: toggle) {
                Image(systemName: expanded ? Icons.unfolded : Icons.folded)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 14, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text(ui: expanded ? "Hide the messages" : "Show the messages"))
        } else {
            Color.clear.frame(width: 14, height: 1)
        }
    }

    /// What the row's commands may do, worked out once each time the row is drawn (only when it
    /// changed, `equatable`).
    private var target: MailCommandTarget {
        let drafts: Set<String> = folder.isDrafts ? [row.folder] : []
        let junk: Set<String> = folder.isJunk ? [row.folder] : []
        let actions = MailActions(selection: MailSelection(rows: [row], draftFolders: drafts, junkFolders: junk))
        let perform = perform
        return MailCommandTarget(actions: actions) { perform($0) }
    }

    private func flagTitle(_ target: MailCommandTarget) -> LocalizedStringKey {
        target.actions.isFlagged ? "Unflag" : "Flag"
    }

    private func hoverActions(_ target: MailCommandTarget) -> some View {
        HStack(spacing: 2) {
            hoverButton(flagTitle(target), target.actions.isFlagged ? Icons.unflag : Icons.flagOutline, .flag, target)
            hoverButton("Archive", Icons.archive, .archive, target)
            hoverButton("Delete", Icons.delete, .delete, target)
        }
    }

    @ViewBuilder private func hoverButton(
        _ title: LocalizedStringKey, _ icon: String, _ command: MailCommand, _ target: MailCommandTarget
    ) -> some View {
        if target.allows(command) {
            Button { perform(command) } label: {
                Image(systemName: icon)
                    .font(.callout)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 22, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text(ui: title))
        }
    }

    @ViewBuilder private func accessibilityActions(_ target: MailCommandTarget) -> some View {
        if let expanded {
            Button(action: toggle) { Text(ui: expanded ? "Hide the messages" : "Show the messages") }
        }
        if target.allows(.flag) {
            Button { perform(.flag) } label: { Text(ui: flagTitle(target)) }
        }
        if target.allows(.archive) {
            Button { perform(.archive) } label: { Text(ui: "Archive") }
        }
        if target.allows(.delete) {
            Button { perform(.delete) } label: { Text(ui: "Delete") }
        }
    }
}

/// What a row's folder is, as its commands need it.
struct MacRowFolder: Equatable {
    var isDrafts: Bool
    var isJunk: Bool
}

/// A message of a conversation listed open under its row: who sent it, when, and its first line.
/// Chosen, it opens the conversation in the reading pane at that message.
struct MacThreadMessageRow: View {
    let message: MailRow
    let label: String
    /// The reading pane shows the conversation at this message.
    let isShown: Bool
    let choose: () -> Void

    private var weight: Font.Weight { message.unread ? .semibold : .regular }

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(message.senderName)
                        .font(.callout.weight(weight))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(message.unread ? Theme.accent : Theme.secondaryText)
                        .fixedSize()
                }
                if !message.shownPreview().isEmpty {
                    Text(message.shownPreview())
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6).fill(isShown ? Theme.accentSoft : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Under the row's text, past its dot, chevron and avatar.
        .padding(.leading, 59)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text(verbatim: RowAccessibility.label(message, time: label, locale: RowAccessibility.locale)))
        .accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
    }
}
#endif
