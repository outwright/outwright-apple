// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// Where the owner has been among the pages of a settings window, as the Mac's System Settings keeps
/// it: the pages open on top of the part's own (`path`, the last the one shown) and the pages gone back
/// from (`ahead`, the next first), for ‹ and ›. Opening a page after going back drops the pages ahead.
struct PageHistory<Page: Hashable>: Equatable {
    private(set) var path: [Page] = []
    private(set) var ahead: [Page] = []

    var canGoBack: Bool { !path.isEmpty }
    var canGoForward: Bool { !ahead.isEmpty }

    mutating func open(_ page: Page) {
        path.append(page)
        ahead = []
    }

    mutating func back() {
        guard let last = path.popLast() else { return }
        ahead.insert(last, at: 0)
    }

    mutating func forward() {
        guard !ahead.isEmpty else { return }
        path.append(ahead.removeFirst())
    }

    /// Another part chosen: its own page, nothing open on it and nothing ahead.
    mutating func reset() {
        path = []
        ahead = []
    }

    /// The stack showed `path` by itself: a page closed itself (a removed account, an account added),
    /// so it is gone, and › brings nothing back.
    mutating func shown(_ shown: [Page]) {
        guard shown != path else { return }
        path = shown
        ahead = []
    }
}
