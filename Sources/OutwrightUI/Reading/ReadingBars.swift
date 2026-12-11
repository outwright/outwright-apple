// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// A note over the body with its button beside it, or under it at the largest text sizes.
private struct NoteLayout<Note: View, Action: View>: View {
    @ViewBuilder let note: () -> Note
    @ViewBuilder let action: () -> Action
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                note()
                action()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack {
                note()
                Spacer()
                action()
            }
        }
    }
}

/// A message in Junk: its links and pictures are turned off, with Not junk.
struct JunkBar: View {
    let notJunk: () -> Void

    var body: some View {
        NoteLayout {
            HStack {
                Image(systemName: Icons.junk)
                    .foregroundStyle(Theme.secondaryText)
                Text(ui: "This message is in Junk. Its links and pictures are turned off.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
            }
        } action: {
            Button(action: notJunk) {
                Text(ui: "Not junk").font(.subheadline.weight(.semibold))
            }
            .accessibilityIdentifier("reading.notJunk")
            .foregroundStyle(Theme.accent)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.separator.opacity(0.5)))
    }
}

/// "Pictures are not downloaded" with Download pictures, and under it the ways to always download
/// them from the sender or their domain, when the message may have that.
struct PicturesBar: View {
    let offer: PictureSenderOffer?
    let allow: () -> Void
    /// Always download from the sender (false) or their domain (true).
    let always: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NoteLayout {
                HStack {
                    Image(systemName: Icons.picturesBlocked)
                        .foregroundStyle(Theme.secondaryText)
                    Text(ui: "Pictures are not downloaded.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                }
            } action: {
                Button(action: allow) {
                    Text(ui: "Download pictures").font(.subheadline.weight(.semibold))
                }
                .accessibilityIdentifier("reading.downloadPictures")
                .foregroundStyle(Theme.accent)
            }
            if let offer {
                VStack(alignment: .leading, spacing: 6) {
                    Button { always(false) } label: {
                        Text(ui: "Always download pictures from \(offer.shownAddress)")
                            .font(.subheadline)
                            .multilineTextAlignment(.leading)
                    }
                    .accessibilityIdentifier("reading.alwaysPicturesSender")
                    if let domain = offer.shownDomain {
                        Button { always(true) } label: {
                            Text(ui: "Always download pictures from \(domain)")
                                .font(.subheadline)
                                .multilineTextAlignment(.leading)
                        }
                        .accessibilityIdentifier("reading.alwaysPicturesDomain")
                    }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.accent)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.separator.opacity(0.5)))
    }
}
