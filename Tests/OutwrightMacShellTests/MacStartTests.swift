// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

/// The Mac app at start: the daemon reached, then the Dock icon shows the unread number (#135).
@MainActor @Suite struct MacStartTests {
    private actor Badges {
        var shown: [Int] = []
        func add(_ count: Int) { shown.append(count) }
    }

    @Test func startingShowsTheUnreadNumberOnTheDock() async throws {
        let engine = ScriptedEngine { request, _ in
            request.command == "mail.unread_count"
                ? [ScriptedEngine.result(.object(["unread": .number(3)]))]
                : [ScriptedEngine.result()]
        }
        let app = AppModel(client: AppModel.engineClient(engine, name: "outwright-mac"), host: IdleEngineHost())
        app.capabilities = .mac
        let badges = Badges()
        app.setBadge = { await badges.add($0) }
        await MacEngine.start(app)
        try await waitUntilAsync("the Dock's number") { await !badges.shown.isEmpty }
        #expect(await badges.shown == [3])
    }
}
