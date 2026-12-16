// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI

/// How a mail list is drawn: roomy for touch (the iPhone and the iPad), or dense as a desktop list
/// is (the Mac).
enum MailListStyle: Equatable {
    case regular
    case dense

    var isDense: Bool { self == .dense }
}

/// Why a mail list has no rows, which decides what it shows in their place.
enum MailListEmptyState: Equatable {
    /// The filter matches nothing: it can be cleared.
    case filtered
    /// There is no account to list mail from.
    case noAccount
    /// The mail is still on its way (the first sync, or the engine not yet heard from).
    case gettingMail
    /// Focused is empty while Other may not be.
    case nothingInFocused
    /// Nothing in the folder.
    case noMail
}

extension InboxModel {
    /// Why the list is empty; nil while it has rows.
    var emptyState: MailListEmptyState? {
        if sections.isEmpty, filter != .all { return .filtered }
        if sections.isEmpty, app.hasNoAccount { return .noAccount }
        if waitsForMail { return .gettingMail }
        if sections.isEmpty, showsFocusedOther, inboxClass == .focused { return .nothingInFocused }
        if sections.isEmpty { return .noMail }
        return nil
    }
}

/// The list with no rows: why, and what to do.
struct MailListEmpty: View {
    let app: AppModel
    @Bindable var inbox: InboxModel
    let style: MailListStyle

    /// Room over "Getting your mail…" for its spinner, growing with the text.
    @ScaledMetric(relativeTo: .headline) private var spinnerRoom: CGFloat = 34
    @ScaledMetric(relativeTo: .body) private var denseSpinnerRoom: CGFloat = 26

    var body: some View {
        switch inbox.emptyState {
        case .filtered:
            ContentUnavailableView {
                Label { Text(ui: "No mail matches the filter") } icon: { Image(systemName: Icons.filter) }
            } actions: {
                Button { inbox.filter = .all } label: { Text(ui: "Clear filter") }
                    .accessibilityIdentifier("inbox.clearFilter")
            }
        case .noAccount:
            NoAccountView(app: app, icon: Icons.mail, message: "Add an account to read your mail.")
        case .gettingMail:
            gettingMail
        case .nothingInFocused:
            ContentUnavailableView {
                Label { Text(ui: "Nothing in Focused") } icon: { Image(systemName: Icons.focused) }
            } description: {
                Text(ui: "Newsletters and the like are in Other.")
            } actions: {
                Button { inbox.inboxClass = .other } label: { Text(ui: "See Other") }
                    .accessibilityIdentifier("inbox.seeOther")
            }
        case .noMail:
            ContentUnavailableView {
                Label { Text(ui: "No mail") } icon: { Image(systemName: Icons.folder(inbox.folderKind ?? .inbox)) }
            } description: {
                Text(ui: "Nothing here right now.")
            }
            .accessibilityIdentifier("inbox.empty")
        case nil:
            EmptyView()
        }
    }

    /// The spinner in the room over the text, never over it or over what takes its place: it goes
    /// with the text, so the moment a spinner is otherwise kept does not apply here.
    @ViewBuilder private var gettingMail: some View {
        if style.isDense {
            Text(ui: "Getting your mail…").foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, denseSpinnerRoom)
                .overlay(alignment: .top) {
                    WaitIndicator().controlSize(.small).padding(.top, denseSpinnerRoom / 2)
                }
        } else {
            Text(ui: "Getting your mail…")
                .font(.headline)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.top, spinnerRoom)
                .overlay(alignment: .top) { WaitIndicator().padding(.top, spinnerRoom / 2) }
                .accessibilityElement(children: .combine)
                // Told apart from the moment before the engine has said which accounts there are.
                .accessibilityIdentifier(app.engineAccountsRead ? "inbox.gettingMail" : "inbox.notRead")
        }
    }
}

/// A day's title over its rows. On the roomy list the first day goes without one when it is
/// today, as the newest mail needs no title; the dense list titles every day.
struct MailDayHeader: View {
    let section: DaySection
    let isFirst: Bool
    let style: MailListStyle

    var body: some View {
        if style.isDense {
            Text(verbatim: section.title)
        } else if !isFirst || !Calendar.autoupdatingCurrent.isDateInToday(section.id) {
            SectionHeader(verbatim: section.title)
        }
    }
}

/// The top of the list while pages above it were let go of (in sight, the nearest is read again),
/// or its end (in sight, more is shown, and older mail fetched), with a spinner while that runs.
struct MailListEdge: View {
    enum Edge { case top, end }

    let inbox: InboxModel
    let edge: Edge
    let style: MailListStyle
    /// The edge's height on the roomy list, growing with the text.
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 44
    /// The end has stayed in view since it came into view: the list growing under it is no reach of
    /// the owner's.
    @State private var inView = false

    var body: some View {
        HStack {
            Spacer()
            if style.isDense {
                WaitIndicator(isWaiting).controlSize(.small)
            } else {
                WaitIndicator(isWaiting)
            }
            Spacer()
        }
        .frame(minHeight: style.isDense ? 24 : height)
        .task(id: edge == .top ? inbox.aboveReads : inbox.limit) {
            switch edge {
            case .top: await inbox.loadAbove()
            case .end where inView: await inbox.loadMoreInView()
            case .end:
                inView = true
                await inbox.loadMore()
            }
        }
        // Reached again after it left the view, the end reads a page more.
        .onDisappear { inView = false }
    }

    private var isWaiting: Bool {
        edge == .top || inbox.isLoadingOlder
    }
}
