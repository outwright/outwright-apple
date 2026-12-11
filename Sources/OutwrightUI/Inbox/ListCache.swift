// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// Which list the mail list shows: a folder or every Inbox, Focused or Other (or both, where the
/// Inbox isn't sorted), and the filter.
struct ListKey: Hashable, Sendable {
    var scope: MailScope
    var focus: MailListFocus
    var filter: MailListFilter
}

/// The lists the mail list has shown while the app runs, each with its rows and where the engine's
/// next page starts: a list shown again shows them at once, and the pages it holds are read again
/// behind them. At most `capacity` lists, the one shown longest ago dropped first.
@MainActor final class ListCache {
    /// One list as last shown.
    struct Kept: Equatable {
        var rows: [MailRow]
        /// Where the engine's page after the last row starts; nil when the list ended there.
        var next: String?
        /// Where the last page read started; nil for the first.
        var lastPage: String?
        /// The pages it holds (`InboxModel.heldPages`).
        var pages: [HeldPage] = []
    }

    static let capacity = 8

    private var lists: [ListKey: Kept] = [:]
    /// The keys, the one shown longest ago first.
    private var order: [ListKey] = []

    /// The list as kept, now the one shown last; nil when it isn't.
    func kept(for key: ListKey) -> Kept? {
        guard let kept = lists[key] else { return nil }
        touch(key)
        return kept
    }

    /// Keeps the list as fresh.
    func keep(_ list: Kept, for key: ListKey) {
        lists[key] = list
        touch(key)
        while order.count > Self.capacity, let oldest = order.first {
            order.removeFirst()
            lists[oldest] = nil
        }
    }

    private func touch(_ key: ListKey) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
