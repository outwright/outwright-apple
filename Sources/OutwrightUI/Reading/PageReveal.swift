// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Observation

/// When a message's page is shown: in one step once it is whole (loaded and measured), never drawn
/// in piece by piece; hidden again for another page. Never left hidden: a page that cannot load is
/// shown as far as it got, and one that never says it is whole is shown after `patience`.
@MainActor @Observable
final class PageReveal {
    static let patience = Duration.seconds(3)

    /// The page shown; any other is hidden.
    private var shown: AnyHashable? {
        didSet { if let shown { PerfMarks.shown(.message, content: shown) } }
    }
    /// The pages that have been whole once: their height is known, so while hidden they keep it,
    /// and only a page never whole stands as a placeholder with a spinner.
    private var measured: Set<AnyHashable> = []
    /// The page loading now, and the web view loading it (each web view has its own number).
    @ObservationIgnored private var loading: AnyHashable?
    @ObservationIgnored private var webView: Int?
    /// The web view whose page was last whole.
    @ObservationIgnored private var wholeView: Int?
    /// The page that was whole when it went out of view, until it comes back.
    @ObservationIgnored private var hiddenWhole: AnyHashable?
    /// The pages a web view was made for since they went out of view.
    @ObservationIgnored private var madeSinceLeft: Set<AnyHashable> = []
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    init(
        patience: Duration = PageReveal.patience,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.patience = patience
        self.sleep = sleep
    }

    func isShown(_ page: AnyHashable) -> Bool { shown == page }

    /// The page is hidden and has never been whole: it stands as a placeholder, with a spinner.
    func isFirstLoad(_ page: AnyHashable) -> Bool { shown != page && !measured.contains(page) }

    /// A web view was made for the page, as it is made and before it can say it is whole: the page
    /// waits for this one. Called while the view is being made, so nothing observed changes here;
    /// a page still shown (no leave came first) is hidden on the next turn, unless this web view
    /// has said it is whole by then.
    func made(_ page: AnyHashable, view: Int) {
        loading = page
        webView = view
        madeSinceLeft.insert(page)
        guard shown == page else { return }
        Task { @MainActor [weak self] in
            guard let self, self.webView == view, self.wholeView != view, self.shown == page else { return }
            self.shown = nil
        }
    }

    /// The page went out of view (the message folded, a row scrolled away, something pushed over
    /// it): hidden, its height kept, so a new web view for it never shows at the last one's height.
    func left(_ page: AnyHashable) {
        guard shown == page else { return }
        shown = nil
        hiddenWhole = page
        madeSinceLeft.remove(page)
    }

    /// The page came into view again: shown at once when it is the same web view, whole already;
    /// a new one (`made` since it left) waits until it is whole.
    func appeared(_ page: AnyHashable) {
        guard hiddenWhole == page else { return }
        hiddenWhole = nil
        if !madeSinceLeft.contains(page) { shown = page }
    }

    /// The page is loading: hidden until it is whole, or its patience runs out while it is the one
    /// loading. Ends early when the task waiting is cancelled (another page took its place).
    func wait(for page: AnyHashable) async {
        loading = page
        do { try await sleep(patience) } catch { return }
        guard loading == page, shown != page else { return }
        shown = page
    }

    /// The page of this web view is loaded and measured: shown, unless the web view is no longer
    /// the one loading (a late word from one left behind).
    func whole(_ page: AnyHashable, view: Int) {
        guard view == webView, page == loading else { return }
        shown = page
        measured.insert(page)
        wholeView = view
        hiddenWhole = nil
    }

    /// The page could not be loaded: shown as it is (the plain text stands in where it can).
    func gaveUp(_ page: AnyHashable) {
        shown = page
    }
}
