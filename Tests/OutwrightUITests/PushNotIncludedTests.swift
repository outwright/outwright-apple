// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI
import Testing

@testable import OutwrightUI

/// A build's offering that includes push or leaves it out.
@MainActor final class FakeOffering: Offering {
    let pushIncluded: Bool

    init(pushIncluded: Bool) {
        self.pushIncluded = pushIncluded
    }

    func includes(_ feature: OfferedFeature) -> Bool { pushIncluded }
    func note(for feature: OfferedFeature) -> Text { Text(verbatim: "") }
    func linkTitle() -> Text { Text(verbatim: "") }
    func page() -> AnyView { AnyView(EmptyView()) }
}

/// At launch, where push is not included, the accounts with push on go over to local notices.
@MainActor @Suite struct PushNotIncludedTests {
    private func world(included: Bool, pushed: Bool = true, refuse: Bool = false) async throws -> NotificationsWorld {
        let world = try await NotificationsWorld.make { accounts, anna in
            accounts.push[anna] = .init(enabled: pushed)
            if refuse { accounts.failing["push.disable"] = "push_refused" }
        }
        world.app.modules.offering = FakeOffering(pushIncluded: included)
        await world.app.push.movePushToLocalWhereNotIncluded()
        return world
    }

    @Test func pushOnWithoutItGoesLocal() async throws {
        let world = try await world(included: false)
        #expect(await !world.pushOn())
        #expect(await world.switched() == true)
    }

    @Test func pushOnWithItStays() async throws {
        let world = try await world(included: true)
        #expect(await world.pushOn())
        #expect(await world.switched() == nil)
    }

    /// Local first, so a stop in between never leaves the account with neither.
    @Test func localIsOnBeforePushGoesOff() async throws {
        let world = try await world(included: false)
        let log = await world.mail.accountsFake.log.filter { !$0.hasPrefix("set default_signature") }
        #expect(log == ["set notifications.\(world.anna)", "push.disable \(world.anna)"])
    }

    @Test func failingDisableStillTurnsLocalOn() async throws {
        let world = try await world(included: false, refuse: true)
        #expect(await world.switched() == true)
    }

    @Test func accountWithoutPushIsLeft() async throws {
        let world = try await world(included: false, pushed: false)
        #expect(await world.switched() == nil)
        #expect(await world.world.commands("push.disable").isEmpty)
    }
}
