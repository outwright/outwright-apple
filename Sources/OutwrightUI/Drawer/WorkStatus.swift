// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient
import SwiftUI

/// When the status line shows: only work that has lasted a moment, so a quick check doesn't flash
/// it, and still for a moment after the work ends, so it doesn't flicker between pieces. Work that
/// stops for less than that moment is one stretch of work.
struct WorkStatusTiming: Equatable {
    /// How long work runs before the line shows.
    static let showAfter: TimeInterval = 1
    /// How long the line stays after the work ended; a gap shorter than this joins the work.
    static let keepFor: TimeInterval = 1.5

    /// What the line shows now; nil while it is hidden.
    private(set) var shown: WorkSummary?
    private var latest: WorkSummary?
    /// When the stretch of work began; nil at rest.
    private var since: Date?
    /// When the work last ended, while the stretch may still go on.
    private var endedAt: Date?

    /// The work now is `summary` (nil at rest); when to look again (`tick`), nil when nothing is due.
    mutating func update(_ summary: WorkSummary?, at now: Date) -> Date? {
        latest = summary
        guard let summary else {
            guard since != nil else { return nil }
            let ended = endedAt ?? now
            endedAt = ended
            let gone = ended.addingTimeInterval(Self.keepFor)
            guard now < gone else {
                (shown, since, endedAt) = (nil, nil, nil)
                return nil
            }
            return gone
        }
        if let ended = endedAt, now >= ended.addingTimeInterval(Self.keepFor) { since = nil }
        endedAt = nil
        let began = since ?? now
        since = began
        let due = began.addingTimeInterval(Self.showAfter)
        guard shown != nil || now >= due else { return due }
        shown = summary
        return nil
    }

    /// Looks again at the work last told, at `now`.
    mutating func tick(at now: Date) -> Date? { update(latest, at: now) }
}

/// The status line's state for the views: the summary to show, moved on in time by the timing.
@MainActor @Observable final class WorkStatus {
    private(set) var shown: WorkSummary?
    @ObservationIgnored private var timing = WorkStatusTiming()
    @ObservationIgnored private var due: Task<Void, Never>?

    /// The engine's work now, summed over every account.
    func observe(_ summary: WorkSummary?) {
        schedule(timing.update(summary, at: Date()))
    }

    private func schedule(_ when: Date?) {
        if shown != timing.shown { shown = timing.shown }
        due?.cancel()
        guard let when else { return }
        due = Task { [weak self] in
            let wait = max(0, when.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.schedule(self.timing.tick(at: Date()))
        }
    }
}

extension WorkSummary {
    /// The status line's text, in the interface's language.
    var line: String {
        switch state {
        case .checking: L10n.string("Checking for mail…")
        case let .downloading(done, total):
            String(format: L10n.string("Downloading %@ of %@"), done.formatted(), total.formatted())
        case .sending: L10n.string("Sending your changes")
        case let .waiting(wait): ActivityDetails.why(wait)
        }
    }

}

/// A thin progress bar: filled as far as `fraction`, else a segment running along it while the work
/// goes on, and an empty track while it waits.
struct WorkBar: View {
    let fraction: Double?
    var runs = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.separator)
                if let fraction {
                    Capsule().fill(Theme.accent).frame(width: width * max(0.02, min(fraction, 1)))
                } else if runs {
                    if reduceMotion {
                        Capsule().fill(Theme.accent.opacity(0.6)).frame(width: width)
                    } else {
                        TimelineView(.animation) { timeline in
                            let seconds = timeline.date.timeIntervalSinceReferenceDate
                            let along = seconds.truncatingRemainder(dividingBy: 1.4) / 1.4
                            Capsule().fill(Theme.accent)
                                .frame(width: width * 0.3)
                                .offset(x: width * (along * 1.3 - 0.3))
                        }
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

extension WorkSummary {
    /// Whether the bar runs: not while every piece waits.
    var runs: Bool {
        if case .waiting = state { return false }
        return true
    }
}

/// The status line's text over its bar, sized by the text.
struct WorkStatusLabel: View {
    let summary: WorkSummary
    var font: Font = .footnote

    var body: some View {
        Text(verbatim: summary.line)
            .font(font)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(minWidth: 140, alignment: .leading)
            .padding(.bottom, 8)
            .overlay(alignment: .bottom) { WorkBar(fraction: summary.fraction, runs: summary.runs) }
    }
}

/// The status line on the mail list of a phone or an iPad: a small capsule at its foot, one line of
/// text over a thin bar, while the engine works; tapped, what it is doing. It fades out when the
/// work ends; the list hides it while the undo toast shows.
struct WorkStatusCapsule: View {
    @Bindable var app: AppModel
    @State private var details = false

    var body: some View {
        // The sheet hangs on the stack, always here, so it stays open when the work ends.
        ZStack {
            if let summary = app.workStatus.shown {
                Button { details = true } label: {
                    WorkStatusLabel(summary: summary)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.top, 9)
                        .padding(.bottom, 8)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .transition(.opacity)
                .accessibilityLabel(Text(ui: "What Outwright is doing"))
                .accessibilityValue(Text(verbatim: summary.line))
                .accessibilityIdentifier("work.status")
            }
        }
        .animation(.easeInOut(duration: 0.3), value: app.workStatus.shown == nil)
        .sheet(isPresented: $details) { ActivityDetails(app: app) }
    }
}

/// The status line at the foot of the mail list, beside the floating actions (`beside`, their size):
/// hidden, it gives way to the undo toast and the selection's bar.
struct WorkStatusFoot: ViewModifier {
    let app: AppModel
    let hidden: Bool
    let beside: CGSize

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottomLeading) {
            WorkStatusCapsule(app: app)
                .frame(minHeight: beside.height)
                .padding(.leading, 16)
                .padding(.trailing, 16 + beside.width + 10)
                .padding(.bottom, 12)
                .opacity(hidden ? 0 : 1)
                .allowsHitTesting(!hidden)
                .accessibilityHidden(hidden)
                .animation(.easeInOut(duration: 0.3), value: hidden)
        }
    }
}
