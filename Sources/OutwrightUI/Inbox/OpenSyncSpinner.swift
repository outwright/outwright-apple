// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

#if os(iOS)
    import UIKit

    extension View {
        /// Shows the list's own pull spinner while `spinning`, as a pull does, for the sync an open
        /// of the folder started. Nothing shows when the list has no spinner to show.
        func openSyncSpinner(_ spinning: Bool) -> some View {
            background(OpenSyncSpinner(spinning: spinning).allowsHitTesting(false))
        }
    }

    /// Finds the refresh control `.refreshable` gave the list beside it and runs it while `spinning`.
    private struct OpenSyncSpinner: UIViewRepresentable {
        let spinning: Bool

        /// How long to wait before trying again while a pull's spinner still holds the control.
        static let retry: Duration = .milliseconds(250)
        /// The height of a refresh control not yet laid out, to bring it into sight.
        static let controlHeight: CGFloat = 60

        @MainActor final class Coordinator {
            /// Whether the spinner should show now, as last told.
            var wanted = false
            /// The control this spinner started; only that one is ended here, never a pull's.
            weak var started: UIRefreshControl?
            weak var probe: UIView?
            /// A later try while a pull's spinner holds the control.
            var waiting: Task<Void, Never>?

            func apply() {
                if wanted {
                    guard started == nil, let probe, let scroll = OpenSyncSpinner.list(near: probe),
                        let control = scroll.refreshControl
                    else { return }
                    guard !control.isRefreshing else { return tryAgain() }
                    // Read before the control moves the list's inset.
                    let top = -scroll.adjustedContentInset.top
                    let atTop = scroll.contentOffset.y <= top + 1
                    let height = control.frame.height > 0 ? control.frame.height : OpenSyncSpinner.controlHeight
                    control.beginRefreshing()
                    started = control
                    // At the top of the list, the spinner is brought into sight as a pull does.
                    if atTop { scroll.setContentOffset(CGPoint(x: 0, y: top - height), animated: true) }
                } else {
                    waiting?.cancel()
                    waiting = nil
                    started?.endRefreshing()
                    started = nil
                }
            }

            private func tryAgain() {
                guard waiting == nil else { return }
                waiting = Task { [weak self] in
                    try? await Task.sleep(for: OpenSyncSpinner.retry)
                    guard let self, !Task.isCancelled else { return }
                    waiting = nil
                    apply()
                }
            }
        }

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeUIView(context: Context) -> UIView {
            let probe = UIView()
            probe.isUserInteractionEnabled = false
            context.coordinator.probe = probe
            return probe
        }

        func updateUIView(_ probe: UIView, context: Context) {
            let coordinator = context.coordinator
            coordinator.wanted = spinning
            // After this layout pass: the list may not be in the window yet.
            Task { @MainActor in coordinator.apply() }
        }

        static func dismantleUIView(_ probe: UIView, coordinator: Coordinator) {
            coordinator.wanted = false
            coordinator.apply()
        }

        /// The nearest scroll view with a refresh control around the probe: the probe's ancestors
        /// are searched from the closest out, a few levels at most.
        static func list(near probe: UIView) -> UIScrollView? {
            var level: UIView? = probe.superview
            for _ in 0..<8 {
                guard let ancestor = level else { return nil }
                if let found = scrollView(in: ancestor, depth: 6) { return found }
                level = ancestor.superview
            }
            return nil
        }

        private static func scrollView(in view: UIView, depth: Int) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.refreshControl != nil { return scroll }
            guard depth > 0 else { return nil }
            for child in view.subviews {
                if let found = scrollView(in: child, depth: depth - 1) { return found }
            }
            return nil
        }
    }
#else
    extension View {
        /// The Mac's list shows the sync an open started on its own (`MacMailList`).
        func openSyncSpinner(_ spinning: Bool) -> some View { self }
    }
#endif
