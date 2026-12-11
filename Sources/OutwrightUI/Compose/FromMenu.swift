// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// The middle of compose's header: what is written and the address it is sent from. With more than
/// one address (several accounts, or an account's extra addresses) it is a menu of them (avatar,
/// name and address) under a chevron.
struct FromMenu: View {
    @Bindable var model: ComposeModel
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if model.senders.count < 2 {
            accountLabel
        } else {
            Menu {
                Picker(selection: Binding(get: { model.sender }, set: { model.choose($0) })) {
                    ForEach(model.senders) { sender in
                        if let account = model.accounts.first(where: { $0.id == sender.account }) {
                            let (name, email) = Self.shown(sender, of: account)
                            Label {
                                Text(name.isEmpty ? email : name)
                                if !name.isEmpty { Text(email) }
                            } icon: {
                                avatarImage(account)
                            }
                            .tag(sender)
                        }
                    }
                } label: {
                    Text(ui: "From")
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    accountLabel
                    Image(systemName: Icons.unfolded)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                        // A hint, not text: it stays small so the account keeps the room at large sizes.
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(ui: "From"))
        }
    }

    /// The name and address a sender is shown with: an extra address's own name, else the account's.
    static func shown(_ sender: ComposeSender, of account: ComposeAccount) -> (name: String, email: String) {
        guard !sender.address.isEmpty else { return (account.name, account.email) }
        let extra = account.senders.first { $0.address == sender.address }
        let name = extra?.name ?? ""
        return (name.isEmpty ? account.name : name, sender.address)
    }

    /// An account's avatar as a picture: a menu shows pictures, not views.
    private func avatarImage(_ account: ComposeAccount) -> Image {
        let renderer = ImageRenderer(
            content: Avatar(account, size: 28))
        renderer.scale = displayScale
        guard let image = renderer.cgImage else { return Image(systemName: Icons.person) }
        return Image(decorative: image, scale: displayScale).renderingMode(.original)
    }

    /// At the accessibility sizes the title and address have a row of their own and wrap to a second line.
    private var lines: Int { dynamicTypeSize.isAccessibilitySize ? 2 : 1 }

    private var accountLabel: some View {
        HStack(spacing: 12) {
            if let account = model.account {
                Avatar(account, size: 36)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(ui: title)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(lines)
                Text(model.senderEmail ?? "")
                    .font(.body)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(lines)
                    .truncationMode(.middle)
            }
            // A menu's label is laid out on one line unless told it may grow.
            .fixedSize(horizontal: false, vertical: lines > 1)
        }
    }

    private var title: LocalizedStringKey {
        switch model.purpose {
        case .new: "New message"
        case .reply: "Reply (title)"
        case .forward: "Forward (title)"
        }
    }
}

extension Avatar {
    /// The account's badge, as a message's From shows it.
    init(_ account: ComposeAccount, size: CGFloat) {
        self.init(
            name: account.name, email: account.email, size: size, colorIndex: account.colorIndex,
            initials: account.initials.isEmpty ? nil : account.initials)
    }
}
