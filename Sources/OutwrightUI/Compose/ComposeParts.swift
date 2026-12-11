// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// Suggested people while a recipient is typed.
struct SuggestionList: View {
    let suggestions: [MailAddress]
    let choose: (MailAddress) -> Void

    var body: some View {
        List(suggestions, id: \.email) { person in
            Button {
                choose(person)
            } label: {
                HStack(spacing: 12) {
                    Avatar(name: person.name, email: person.email, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(person.name ?? person.email)
                            .foregroundStyle(.primary)
                        if person.name != nil {
                            Text(person.email)
                                .font(.subheadline)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
    }
}

/// The files attached that the text doesn't show (`ComposeModel.chips`; a picture in the text is
/// no chip, as in Outlook), each opened with a tap (so a diagnostics report can be read before it is
/// sent) and each removable.
struct AttachmentChips: View {
    let model: ComposeModel
    @State private var opening: ShownAttachment?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.chips.filter(model.attachments.indices.contains), id: \.self) { index in
                    let attachment = model.attachments[index]
                    HStack(spacing: 6) {
                        Button {
                            opening = ShownAttachment(file: attachment)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: Icons.attachment)
                                Text(attachment.name)
                                    .lineLimit(1)
                                Text(ByteCountFormatter.string(
                                    fromByteCount: Int64(attachment.data.count), countStyle: .file))
                                    .foregroundStyle(Theme.secondaryText)
                            }
                        }
                        .buttonStyle(.plain)
                        Button {
                            if model.attachments.indices.contains(index) { model.attachments.remove(at: index) }
                        } label: {
                            Image(systemName: Icons.clear)
                                .foregroundStyle(Theme.secondaryText)
                        }
                        .accessibilityLabel(Text(ui: "Remove"))
                    }
                    .font(.footnote)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.accentSoft, in: .capsule)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .opensAttachment($opening)
    }
}

/// Under the subject of a reply whose original couldn't be loaded: it opens without the quote, and says so.
/// A draft kept from an address the account no longer has: it goes from the address shown above.
struct FromGoneRow: View {
    let address: String

    var body: some View {
        Label {
            Text(ui: "This draft was written from \(address), which this account no longer sends from.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: Icons.warning)
        }
        .font(.footnote)
        .foregroundStyle(Theme.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .accessibilityIdentifier("compose.fromGone")
    }
}

/// Another sender chosen whose signature couldn't be had: the one before stays in the body, and says so.
struct SignatureNotChangedRow: View {
    var body: some View {
        Label {
            // Placeholder until the row's own text is approved.
            Text(ui: "Try again later.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: Icons.warning)
        }
        .font(.footnote)
        .foregroundStyle(Theme.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .accessibilityIdentifier("compose.signatureNotChanged")
    }
}

struct NotQuotedRow: View {
    var body: some View {
        Label {
            Text(ui: "The original couldn't be loaded, so it isn't quoted.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: Icons.warning)
        }
        .font(.footnote)
        .foregroundStyle(Theme.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .accessibilityIdentifier("compose.notQuoted")
    }
}
