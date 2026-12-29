// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// The nothing-new notices left in Notification Centre: a push with nothing to tell cannot be
/// dropped without the filtering entitlement, so each lands quietly, all under one thread
/// (`PushShowing.quietThread`). Only the latest is kept: the extension clears the earlier ones on each
/// push, and the app when it comes to the front.
public struct QuietNotices: Sendable {
    private let center: any NoticeCenter

    public init(center: any NoticeCenter = SystemNoticeCenter()) {
        self.center = center
    }

    /// Asks for the nothing-new notices delivered before `before` to be removed, never the request
    /// `keeping`: a push at work keeps its own notice, and one begun since keeps its own.
    public func clear(keeping: String? = nil, before: Date = .distantFuture) async {
        let stale = await center.delivered()
            .filter { $0.thread == PushShowing.quietThread && $0.id != keeping && $0.date < before }
            .map(\.id)
        guard !stale.isEmpty else { return }
        center.removeDelivered(stale)
    }
}
