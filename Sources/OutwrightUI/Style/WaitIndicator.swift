// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Observation
import SwiftUI

/// Whether a wait shows its spinner: only once it has lasted `delay`, so a wait that ends within a
/// moment (a local read) shows nothing; once shown, for at least `minimum`, so it never flickers.
@MainActor @Observable
final class DelayedFlag {
    static let delay = Duration.milliseconds(250)
    static let minimum = Duration.milliseconds(400)

    private(set) var isShown = false
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let minimum: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var waiting = false
    /// The spinner has stood its minimum since it was last shown.
    @ObservationIgnored private var stoodMinimum = false
    /// Counts the waits begun and ended: a sleep of an earlier one changes nothing when it ends.
    @ObservationIgnored private var turn = 0
    /// The sleep under way and what follows it (a test waits for it to have run).
    @ObservationIgnored private(set) var timer: Task<Void, Never>?

    init(
        delay: Duration = DelayedFlag.delay, minimum: Duration = DelayedFlag.minimum,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.delay = delay
        self.minimum = minimum
        self.sleep = sleep
    }

    /// The wait began (true) or ended (false).
    func set(_ isWaiting: Bool) {
        guard isWaiting != waiting else { return }
        waiting = isWaiting
        if isWaiting {
            // Shown still: it stays, its minimum running on.
            guard !isShown else { return }
            after(delay) { flag in
                flag.isShown = true
                flag.stoodMinimum = false
                flag.after(flag.minimum) { flag in
                    flag.stoodMinimum = true
                    if !flag.waiting { flag.isShown = false }
                }
            }
        } else {
            guard isShown else {
                cancel()
                return
            }
            if stoodMinimum { isShown = false }
            // Else hidden once the minimum is over, by the sleep running.
        }
    }

    /// Runs `then` after `duration`, unless another wait began or ended meanwhile.
    private func after(_ duration: Duration, then: @escaping @MainActor (DelayedFlag) -> Void) {
        turn &+= 1
        let mine = turn
        let sleep = sleep
        timer = Task { [weak self] in
            do { try await sleep(duration) } catch { return }
            guard let self, self.turn == mine else { return }
            then(self)
        }
    }

    private func cancel() {
        turn &+= 1
        timer?.cancel()
        timer = nil
    }
}

/// `content` (a spinner) while `isWaiting`, but only once the wait has lasted a moment, and then
/// for at least a moment (`DelayedFlag`). It takes no room: the spinner is drawn over its place, so
/// nothing moves when it comes or goes. For the moment to hold, it stays in view bound to the wait,
/// rather than taken away when the wait ends.
struct WaitIndicator<Content: View>: View {
    let isWaiting: Bool
    @ViewBuilder let content: () -> Content
    @State private var flag = DelayedFlag()

    init(_ isWaiting: Bool = true, @ViewBuilder content: @escaping () -> Content) {
        self.isWaiting = isWaiting
        self.content = content
    }

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            // Drawn over what may be live content a moment: never takes a tap or the VoiceOver focus.
            .overlay {
                if flag.isShown { content().fixedSize().allowsHitTesting(false).accessibilityHidden(true) }
            }
            .onChange(of: isWaiting, initial: true) { _, waiting in flag.set(waiting) }
            // Seen again (a row scrolled back into view): the wait, if it goes on, shows again.
            .onAppear { flag.set(isWaiting) }
            .onDisappear { flag.set(false) }
    }
}

extension WaitIndicator where Content == ProgressView<EmptyView, EmptyView> {
    /// A plain spinner, shown as `WaitIndicator` says.
    init(_ isWaiting: Bool = true) {
        self.init(isWaiting) { ProgressView() }
    }
}
