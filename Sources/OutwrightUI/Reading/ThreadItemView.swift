// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI

/// One message of the conversation: open (sender, body, pictures bar, attachments) or a line.
struct ThreadItemView: View {
    @ScaledMetric(relativeTo: .body) private var moreWidth: CGFloat = 32
    @ScaledMetric(relativeTo: .body) private var moreHeight: CGFloat = 24
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    let app: AppModel
    let item: ThreadItem
    let model: ThreadModel
    let onLink: (URL) -> Void
    let onPerson: (MailAddress) -> Void
    let menu: () -> AnyView
    /// Which of the message this view shows: all of it, or (for the one message of the Mac's pane or
    /// window) its header held above, or its body under it.
    var part: ThreadItemPart = .whole
    /// What the header and the body of this message share: kept by the conversation, so the two
    /// parts agree, and a message moving between them keeps it.
    let look: ItemLook
    @State private var webHeight: CGFloat = 60
    /// The meeting card is shown: the calendar part it stands for is not listed as an attachment.
    @State private var cardShown = false
    /// The web view has loaded and measured the body (for these settings), so it shows in one
    /// step; until then a spinner stands in, after a moment.
    @State private var reveal = PageReveal()

    /// What the body's page is made for: a change of any of them makes a new one.
    var body: some View {
        if part == .header {
            heldTop
        } else {
            // One shape for whole and body, so the body keeps its page when the header comes or
            // goes; held, the space over it (6 under the header, the divider, 6 here) is the 12 the
            // header has over it whole, give or take the divider, so it keeps its place on screen too.
            VStack(alignment: .leading, spacing: 12) {
                if part == .whole { top }
                if item.isExpanded {
                    content(bars: part == .whole)
                }
            }
            .padding(.top, part == .body ? 6 : 14)
            .padding(.bottom, 14)
            .contentShape(Rectangle())
        }
    }

    /// Sender and recipients, with the time and the message's buttons beside them, or under them at the
    /// largest text sizes.
    private var header: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 12) { avatar; who }
                    HStack(spacing: 8) {
                        stamp
                        Spacer(minLength: 8)
                        if item.isExpanded { buttons }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    avatar
                    who
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 6) {
                        stamp
                        if item.isExpanded { buttons }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture {
            // The one message held under its header stays open.
            guard part == .whole else { return }
            Task { await model.toggle(item.id) }
        }
    }

    private var avatar: some View {
        Avatar(name: item.row.from.name, email: item.row.from.email, size: 40)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: senderName))
            .accessibilityHint(Text(ui: "Opens the contact card"))
            .accessibilityAddTraits(.isButton)
            .onTapGesture { onPerson(item.row.from) }
    }

    private var who: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(senderName)
                .font(.title3)
                .lineLimit(1)
                .accessibilityHint(Text(ui: "Opens the contact card"))
                .accessibilityAddTraits(.isButton)
                .onTapGesture { onPerson(item.row.from) }
                .modifier(DraggableAddress(address: item.row.from, enabled: app.capabilities.windows))
            if item.isExpanded {
                // Its own tap, so it opens the header to who the message went to rather than folding it.
                Text(recipients)
                    .font(.body)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture { model.toggleDetails(item.id) }
                    .accessibilityHint(Text(ui: "Shows who it went to"))
                    .accessibilityAddTraits(.isButton)
            } else {
                Text(item.row.shownPreview())
                    .font(.body)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
        }
    }

    /// The flag and the time: with the date for older mail once the message is open.
    private var stamp: some View {
        HStack(spacing: 4) {
            if item.row.flagged {
                Image(systemName: Icons.flag)
                    .foregroundStyle(Theme.flag)
                    .accessibilityLabel(Text(ui: "Flagged"))
            }
            Text(item.isExpanded
                ? DaySections.readingLabel(item.row.date, now: Date())
                : DaySections.rowLabel(item.row.date, now: Date(), calendar: .autoupdatingCurrent))
                .lineLimit(1)
                .fixedSize()
        }
        .font(.subheadline)
        .foregroundStyle(Theme.secondaryText)
    }

    /// Reply to this message, and its ⋯.
    private var buttons: some View {
        HStack(spacing: 4) {
            if colorScheme == .dark, item.content?.html != nil, !look.webUnavailable {
                Button { look.asWritten.toggle() } label: {
                    Image(systemName: look.asWritten ? Icons.darkBackground : Icons.lightBackground)
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: moreWidth, height: moreHeight)
                }
                .accessibilityLabel(Text(ui: look.asWritten ? "Dark background" : "Light background"))
            }
            Button { app.compose(.reply(item.id)) } label: {
                Image(systemName: Icons.reply)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: moreWidth, height: moreHeight)
            }
            .accessibilityLabel(Text(ui: "Reply"))
            Menu {
                menu()
            } label: {
                Image(systemName: Icons.more)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: moreWidth, height: moreHeight)
            }
            .menuIndicator(.hidden)
            .accessibilityLabel(Text(ui: "More"))
            .accessibilityIdentifier("message.more")
        }
    }

    private var senderName: String {
        item.row.senderName
    }

    /// "To you" when the account's own address is a recipient, else the recipients.
    private var recipients: String {
        switch model.recipients(of: item) {
        case .you:
            return String(localized: "To you", bundle: .module)
        case .others(let names):
            let list = names.prefix(4).joined(separator: ", ")
            return String(localized: "To \(list)", bundle: .module)
        }
    }

    /// The body, or its place while it is read: the spinner over that place is kept in view a
    /// moment after the body comes (`WaitIndicator`), never the body held back.
    /// Nothing at all while there is nothing to show, as before the body is asked for.
    @ViewBuilder private func content(bars showsBars: Bool) -> some View {
        let waiting = item.isLoading && item.content == nil
        if waiting || item.content != nil || item.failed || item.bodyFailed {
            VStack(alignment: .leading, spacing: 12) { loaded(bars: showsBars, waiting: waiting) }
                .overlay(alignment: .top) { WaitIndicator(waiting).padding(.top, Self.waitingPlace / 2) }
        }
    }

    /// Room the spinner has while a body or its page is on its way.
    private static let waitingPlace: CGFloat = 44

    @ViewBuilder private func loaded(bars showsBars: Bool, waiting: Bool) -> some View {
        if waiting {
            Color.clear.frame(maxWidth: .infinity).frame(height: Self.waitingPlace)
        } else if let content = item.content {
            if showsBars { bars(content) }
            if content.phishing {
                PhishingBanner { model.notPhishing(item.id) }
                    .padding(.horizontal, 16)
            }
            if let offer = content.unsubscribe, !model.shutsContent {
                UnsubscribeBanner(offer: offer, state: model.unsubscribing[item.id]) {
                    if let page = model.unsubscribe(item.id) { onLink(page) }
                }
                .padding(.horizontal, 16)
            }
            if item.row.invitation {
                InvitationCard(app: app, message: item.id, hidesCalendarPart: $cardShown)
                    .padding(.horizontal, 16)
            }
            if content.isUnreadable { UnreadableNote() }
            messageBody(content)
            let files = content.files(besideCard: cardShown)
            if !files.isEmpty {
                AttachmentList(
                    message: item.id, attachments: files, actions: app.modules.attachmentActions,
                    account: app.engineAccounts.first { $0.id == item.row.account }
                ).padding(.horizontal, 16)
            }
        } else if item.failed || item.bodyFailed {
            Text(ui: "This message couldn't be loaded. Pull down in the list to try again.")
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private func messageBody(_ content: MessageContent) -> some View {
        if let html = content.html, !look.webUnavailable {
            // In Junk a link does nothing and pictures are never fetched: Not junk opens them up.
            let junk = model.shutsContent
            let remote = item.allowsRemote && !junk && (content.facts?.allowsRemoteContent ?? true)
            let key = WebKey(content: content, remote: remote, dark: colorScheme == .dark, asWritten: look.asWritten)
            let shown = reveal.isShown(key)
            // Never whole yet: a placeholder and a spinner; hidden after it was whole (out of view,
            // or loading again): its height kept, no spinner, so nothing moves.
            let firstLoad = reveal.isFirstLoad(key)
            ZStack(alignment: .top) {
                LockedWebView(
                    html: html, source: content.source, pictures: content.pictures, allowRemote: remote, dark: key.dark,
                    adaptsColors: !look.asWritten, height: $webHeight, onLink: { if !junk { onLink($0) } },
                    onUnavailable: {
                        reveal.gaveUp(key)
                        look.webUnavailable = true
                    }, onShown: { reveal.whole(key, view: $0) }, onMade: { reveal.made(key, view: $0) }
                )
                .id(key)
                .frame(height: firstLoad ? 1 : webHeight)
                .opacity(shown ? 1 : 0)
                if firstLoad {
                    // In the body's place until the web view has laid it out.
                    Color.clear.frame(maxWidth: .infinity).frame(height: Self.waitingPlace)
                }
            }
            .overlay(alignment: .top) { WaitIndicator(firstLoad).padding(.top, Self.waitingPlace / 2) }
            // Out of view, the page is hidden, so a new web view for it on its return (the message
            // opened again) waits until whole; the same one (scrolled back, uncovered) shows again.
            .onDisappear { reveal.left(key) }
            .onAppear { reveal.appeared(key) }
            .onChange(of: key) { old, _ in reveal.left(old) }
            .task(id: key) { await reveal.wait(for: key) }
        } else {
            plain(content)
        }
    }

    private func plain(_ content: MessageContent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(content.text ?? "")
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if content.isShortened {
                Text(ui: "This message is long; only its beginning is shown.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.horizontal, 16)
    }
}

extension ThreadItemView {
    /// The header opened in place: To, Cc and Bcc, each recipient with name and address, then the date.
    var details: some View {
        let groups = model.recipientGroups(of: item)
        return VStack(alignment: .leading, spacing: 10) {
            people("To", groups.to)
            if !groups.cc.isEmpty { people("Cc", groups.cc) }
            if !groups.bcc.isEmpty { people("Bcc", groups.bcc) }
            Text(item.row.date.formatted(date: .complete, time: .shortened))
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(.leading, 16 + 40 + 12)
        .padding(.trailing, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func people(_ label: LocalizedStringKey, _ addresses: [MailAddress]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ui: label).font(.subheadline).foregroundStyle(Theme.secondaryText)
            ForEach(Array(addresses.enumerated()), id: \.offset) { _, address in
                Button { onPerson(address) } label: {
                    Text(verbatim: MessageDetails.format(address)).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                .accessibilityHint(Text(ui: "Opens the contact card"))
            }
        }
    }
}

/// What a message held under its header shows above its body.
extension ThreadItemView {
    /// A held message's header, its marks and the bar over its body.
    private var heldTop: some View {
        VStack(alignment: .leading, spacing: 12) {
            top
            if item.isExpanded, let content = item.content { bars(content) }
        }
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    /// The header with what opens under it: who it went to, and the protection's marks.
    @ViewBuilder private var top: some View {
        header
        if item.isExpanded, item.showsDetails { details }
        if item.isExpanded, let facts = item.content?.facts,
            let screens = app.modules.screens(for: facts.protection) {
            // Apart from the header, so a tap on a mark (or its Verify, Find key) never folds the message.
            let id = item.id
            screens.readingMarks(facts, sender: item.row.from) {
                await model.reverify(id)
            }
                .padding(.leading, 16 + 40 + 12)
                .padding(.trailing, 16)
        }
    }

    /// The bar over the body: Not junk in Junk, else Download pictures while they are held back.
    @ViewBuilder private func bars(_ content: MessageContent) -> some View {
        if model.isInJunk {
            JunkBar { model.notJunk() }
                .padding(.horizontal, 16)
        } else if !model.shutsContent, content.offersRemotePictures, !item.allowsRemote, !look.webUnavailable {
            let id = item.id
            PicturesBar(
                offer: model.pictureOffer(id), allow: { model.allowPictures(id) },
                always: { domain in model.alwaysAllowPictures(id, domain: domain) })
            .padding(.horizontal, 16)
        }
    }
}

/// Which of a message a `ThreadItemView` shows.
enum ThreadItemPart: Equatable {
    /// Header and body, one under the other.
    case whole
    /// The header, its marks and the bar over the body: held above the body.
    case header
    /// The body, under a header held above it.
    case body
}

/// What the header and the body of one message share: the owner's choice to see it as written, and
/// whether its page could be set up.
@MainActor @Observable final class ItemLook {
    var asWritten = false
    var webUnavailable = false
}

/// The conversation's looks, one per message, made the first time a message asks.
@MainActor final class ItemLooks {
    private var looks: [String: ItemLook] = [:]

    func look(_ id: String) -> ItemLook {
        if let look = looks[id] { return look }
        let look = ItemLook()
        looks[id] = look
        return look
    }
}
