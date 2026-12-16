// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightClient

/// The app's ask for the home reaches a watch under the same app group; a watch ends once.
@Suite struct HomeRequestsTests {
    @Test func anAskReachesTheWatch() async throws {
        let group = "group.example.\(UUID().uuidString)"
        let heard = Mutex(0)
        let watch = DarwinHomeRequests(appGroup: group).watch { heard.withLock { $0 += 1 } }
        DarwinHomeRequests(appGroup: group).ask()
        try await waitUntilAsync("the ask heard") { heard.withLock { $0 } == 1 }
        watch.end()
        watch.end()
    }
}
