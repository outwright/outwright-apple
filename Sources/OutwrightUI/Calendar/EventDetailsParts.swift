// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

/// Join for a meeting: opens its link outside the app on the owner's tap. Filled under an event's
/// title, smaller on an agenda row.
struct JoinButton: View {
    let url: URL
    var prominent = false
    @Environment(\.openURL) private var openURL
    /// A link off the meeting services (the event's own may name any host) asks first, showing where
    /// it goes: an invitation is anyone's text.
    @State private var asking = false

    var body: some View {
        Button {
            if EventLinks.isMeetingService(url) { openURL(url) } else { asking = true }
        } label: {
            Label { Text(ui: "Join") } icon: { Image(systemName: Icons.join) }
                .font(prominent ? .body.weight(.semibold) : .subheadline.weight(.semibold))
                .frame(minHeight: prominent ? 36 : 28)
        }
        .buttonStyle(.borderedProminent)
        .tint(Theme.accent)
        .accessibilityHint(Text(verbatim: url.host() ?? url.absoluteString))
        .accessibilityIdentifier("event.join")
        .confirmationDialog(Text(ui: "Open this link?"), isPresented: $asking, titleVisibility: .visible) {
            Button { openURL(url) } label: { Text(ui: "Open") }
            Button(role: .cancel) {} label: { Text(ui: "Cancel") }
        } message: {
            Text(ui: "Goes to \(url.host() ?? url.absoluteString)")
        }
    }
}

extension EventDetailsView {
    // swiftlint:disable:next line_length
    static let conflictMessage: LocalizedStringKey = "The event was changed on the server meanwhile. Apply your change again on top of the new version, or discard it."
    // swiftlint:disable:next line_length
    static let conflictsMessage: LocalizedStringKey = "The event was changed on the server meanwhile. Apply your changes again, in order, on top of the new version, or discard them."

    func row(_ icon: String, @ViewBuilder _ body: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: icon)
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6, content: body)
            Spacer(minLength: 0)
        }
    }

    static func color(_ response: Attendee.Response) -> Color {
        switch response {
        case .accepted: Theme.success
        case .declined: Theme.delete
        case .tentative: Theme.warning
        case .delegated, .needsAction: Theme.secondaryText
        }
    }

    static func response(_ response: Attendee.Response) -> LocalizedStringKey {
        switch response {
        case .accepted: "Accepted"
        case .declined: "Declined"
        case .tentative: "Tentative"
        case .delegated: "Delegated"
        case .needsAction: "No answer yet"
        }
    }
}

/// The place and the links of the details.
extension EventDetailsView {
    /// The place: a button to Maps, or plain text when it holds a link.
    @ViewBuilder func place(_ text: String) -> some View {
        row(Icons.place) {
            if let maps = EventLinks.maps(for: text) {
                Button { openURL(maps) } label: {
                    Text(verbatim: text).multilineTextAlignment(.leading).foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(ui: "Opens in Maps"))
                .accessibilityIdentifier("event.place")
            } else {
                Text(verbatim: text).textSelection(.enabled)
            }
        }
    }

    /// The links but the meeting's, behind More links: each shows its whole address.
    var links: some View {
        row(Icons.link) {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.otherLinks, id: \.self) { url in
                        Button { openURL(url) } label: {
                            Text(verbatim: url.absoluteString).lineLimit(2).multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.accent)
                    }
                }
                .padding(.top, 6)
            } label: {
                Text(ui: "More links")
            }
            .tint(Theme.secondaryText)
            .accessibilityIdentifier("event.moreLinks")
        }
    }
}
