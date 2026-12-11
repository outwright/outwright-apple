// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// One conversation in the phone's list: the shared row, roomy.
struct MessageRowView: View {
    let row: MailRow
    let label: String
    /// The account's colour, shown when several accounts are listed together.
    var accountColor: Color?
    /// The folder the message is in, shown where mail from several folders is listed (search).
    var folderName: String?
    /// In selection mode, whether the row is chosen (a check in place of the avatar); nil otherwise.
    var isSelected: Bool?

    var body: some View {
        MessageRowContent(
            row: row, label: label, style: .regular, accountColor: accountColor, folderName: folderName,
            isSelected: isSelected)
    }
}

/// One conversation in a mail list, on the phone and the Mac alike: unread dot, avatar, sender, time,
/// subject with its badges, and the preview. Unread rows have a semibold sender and subject and the
/// time in the accent. Roomy, the time stands by the sender and the badges by the subject, with two
/// lines of preview; dense, the badges stand by the sender and the time by the subject, with one.
struct MessageRowContent<Lead: View, Badges: View>: View {
    let row: MailRow
    let label: String
    let style: MailListStyle
    /// Every row this one height, bounded both ways (the Mac's table takes it as it is and never
    /// measures a row's lines to find it); nil, the row takes what it needs.
    var rowHeight: CGFloat?
    /// The account's colour, shown when several accounts are listed together.
    var accountColor: Color?
    /// The folder the message is in, shown where mail from several folders is listed (search).
    var folderName: String?
    /// In selection mode, whether the row is chosen (a check in place of the avatar); nil otherwise.
    var isSelected: Bool?
    /// What stands between the dot and the avatar (the Mac's chevron).
    let lead: Lead
    /// What stands where the badges do (the Mac's buttons under the pointer).
    let badges: Badges
    @ScaledMetric(relativeTo: .body) private var dotTop: CGFloat = 14

    init(
        row: MailRow, label: String, style: MailListStyle, rowHeight: CGFloat? = nil, accountColor: Color? = nil,
        folderName: String? = nil, isSelected: Bool? = nil, @ViewBuilder lead: () -> Lead,
        @ViewBuilder badges: () -> Badges
    ) {
        self.row = row
        self.label = label
        self.style = style
        self.rowHeight = rowHeight
        self.accountColor = accountColor
        self.folderName = folderName
        self.isSelected = isSelected
        self.lead = lead()
        self.badges = badges()
    }

    private var dense: Bool { style.isDense }
    private var weight: Font.Weight { row.unread ? .semibold : .regular }
    private var subject: String { row.shownSubject.isEmpty ? L10n.string("(No subject)") : row.shownSubject }

    var body: some View {
        HStack(alignment: .top, spacing: dense ? 6 : 10) {
            Circle()
                .fill(row.unread ? Theme.accent : Color.clear)
                .frame(width: dense ? 7 : 8, height: dense ? 7 : 8)
                .padding(.top, dense ? 13 : dotTop)
            lead
            picture
            if dense {
                VStack(alignment: .leading, spacing: 1) { denseLines }
            } else {
                VStack(alignment: .leading, spacing: 2) { regularLines }
            }
        }
        .padding(.vertical, dense ? 3 : 8)
        // The account's stripe stands inside the row, at the leading edge of the dot's column.
        .padding(.leading, accountColor == nil ? 0 : 6)
        .modifier(RowHeight(height: rowHeight))
        .overlay(alignment: .leading) {
            if let accountColor {
                Capsule().fill(accountColor).frame(width: 3).padding(.vertical, dense ? 6 : 10)
            }
        }
        // The badges are pictures; the label says them in words.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: RowAccessibility.label(row, time: label, locale: RowAccessibility.locale)))
        .accessibilityAddTraits(isSelected == true ? .isSelected : [])
    }

    /// The avatar, or in selection mode a check in its place.
    @ViewBuilder private var picture: some View {
        let size: CGFloat = dense ? 32 : 40
        if let isSelected {
            Image(systemName: isSelected ? Icons.rowSelected : Icons.rowUnselected)
                .font(.title2)
                .foregroundStyle(isSelected ? Theme.accent : Theme.secondaryText)
                .frame(width: size, height: size)
        } else {
            Avatar(name: row.from.name, email: row.from.email, size: size)
                .padding(.top, dense ? 2 : 0)
        }
    }

    @ViewBuilder private var regularLines: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(row.senderName)
                .font(.body.weight(weight))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(label)
                .font(.footnote.weight(weight))
                .foregroundStyle(row.unread ? Theme.accent : Theme.secondaryText)
        }
        HStack(spacing: 8) {
            Text(subject)
                .font(.subheadline.weight(weight))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let folderName {
                Text(verbatim: folderName)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.separator))
                    .lineLimit(1)
            }
            badges
        }
        if let notSent = row.notSent {
            Text(notSent.reason(from: row.from.email))
                .font(.subheadline)
                .foregroundStyle(Theme.delete)
                .lineLimit(2)
        }
        if !row.shownPreview().isEmpty {
            Text(row.shownPreview())
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(2)
        }
    }

    @ViewBuilder private var denseLines: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(row.senderName)
                .font(.body.weight(weight))
                .lineLimit(1)
            Spacer(minLength: 6)
            badges
        }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(subject)
                .font(.callout.weight(weight))
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(label)
                .font(.caption.weight(weight))
                .foregroundStyle(row.unread ? Theme.accent : Theme.secondaryText)
                .fixedSize()
        }
        if let notSent = row.notSent {
            Text(notSent.reason(from: row.from.email))
                .font(.callout)
                .foregroundStyle(Theme.delete)
                .lineLimit(1)
        } else if !row.shownPreview().isEmpty {
            Text(row.shownPreview())
                .font(.callout)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
        }
    }
}

extension MessageRowContent where Lead == EmptyView, Badges == RowBadges {
    /// The row with its badges and nothing before the avatar.
    init(
        row: MailRow, label: String, style: MailListStyle, accountColor: Color? = nil, folderName: String? = nil,
        isSelected: Bool? = nil
    ) {
        self.init(
            row: row, label: label, style: style, accountColor: accountColor, folderName: folderName,
            isSelected: isSelected, lead: { EmptyView() }, badges: { RowBadges(row: row) })
    }
}

/// A row of a fixed height, when it has one.
private struct RowHeight: ViewModifier {
    let height: CGFloat?

    func body(content: Content) -> some View {
        if let height {
            content.frame(
                minWidth: 0, maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        } else {
            content
        }
    }
}

/// A row's badges: protected, flagged, an invitation, attachments, and the conversation's count.
struct RowBadges: View {
    let row: MailRow

    var body: some View {
        if row.protected {
            Image(systemName: Icons.locked).foregroundStyle(Theme.secondaryText).font(.subheadline)
        }
        if row.flagged {
            Image(systemName: Icons.flag).foregroundStyle(Theme.flag).font(.subheadline)
        }
        if row.invitation {
            Image(systemName: Icons.meeting).foregroundStyle(Theme.secondaryText).font(.subheadline)
        }
        if row.hasAttachments {
            Image(systemName: Icons.attachment).foregroundStyle(Theme.secondaryText).font(.subheadline)
        }
        if row.threadCount > 1 {
            Text("\(row.threadCount)")
                .font(.subheadline)
                .foregroundStyle(row.unread ? Theme.accent : Theme.secondaryText)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(row.unread ? Theme.accentSoft : Color.clear)
                        .stroke(row.unread ? Color.clear : Theme.separator, lineWidth: 1))
        }
    }
}
