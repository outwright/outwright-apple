// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

/// SwiftUI makes the root view again each time the scene's content is evaluated: making it again
/// must leave the engine alone, or every evaluation lists the mail and reads the calendars anew.
@MainActor @Suite struct RootViewMakingTests {
    /// Waits for the reads `screens` started.
    private func settled(_ screens: RootScreens) async {
        await screens.inbox.settled()
        await screens.calendar.settled()
        await screens.contacts.settled()
    }

    @Test func makingTheRootViewAgainAsksTheEngineNothing() async throws {
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            await mail.add(account)
        }
        let before = await world.engine.commands.count
        _ = RootView(app: world.app)
        await settled(world.app.screens { RootScreens(app: world.app) })
        let asked = await world.engine.commands.count
        let making = asked - before
        try #require(making > 0, "the screens' first making reads")
        _ = RootView(app: world.app)
        _ = RootView(app: world.app)
        // Screens made behind them, by the same path: once their reads are done, any the two makings
        // started are too, and only these screens' own have been asked.
        await settled(RootScreens(app: world.app))
        #expect(await world.engine.commands.count == asked + making)
    }
}
