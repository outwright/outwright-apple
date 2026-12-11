// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// A published calendar the fake engine serves at this address.
let feedAddress = "https://example.org/s3cr3t/calendar.ics"

/// The app on a fake engine whose web holds the synthetic feed (three events, "Work").
@MainActor
func feedWorld() async throws -> MailWorld {
    try await MailWorld.make { mail in
        await mail.changeCalendar { $0.feeds[feedAddress] = SubscriptionPreview(name: "Work", events: 3) }
    }
}

/// Subscribed calendars on the engine: checked, added, renamed and removed through its commands;
/// keeping the address secret is the engine's (its tests).
@MainActor @Suite struct SubscriptionsTests {
    @Test func testSubscriptionPreviewAndAdd() async throws {
        let world = try await feedWorld()
        let preview = try await world.app.settings.checkSubscription(" \(feedAddress) ")
        #expect(preview == SubscriptionPreview(name: "Work", events: 3))
        let cal = try await world.app.settings.addSubscription(feedAddress, name: "Jobb", color: 0x2E9E6B)
        let added = await world.commands("subscriptions.add").map(\.params)
        #expect(added == [["address": feedAddress, "name": "Jobb", "color": "#2E9E6B"]])
        let held = try #require(await world.app.settings.subscriptions().first)
        #expect(held.id == cal && held.name == "Jobb" && held.subscribed)
    }

    @Test func aFeedThatFailsSaysWhy() async throws {
        let world = try await feedWorld()
        await #expect(throws: SubscriptionAddError.failed(.unreachable)) {
            try await world.app.settings.checkSubscription("https://example.org/gone.ics")
        }
        await #expect(throws: SubscriptionAddError.badAddress) {
            try await world.app.settings.checkSubscription("http://example.org/c.ics")
        }
    }

    @Test func renameAndRecolour() async throws {
        let world = try await feedWorld()
        let cal = try await world.app.settings.addSubscription(feedAddress, name: "One", color: nil)
        let changed = try await world.app.settings.updateSubscription(cal, name: "Ett", color: 0x2E9E6B)
        #expect(changed.name == "Ett" && changed.colorValue == 0x2E9E6B)
        let held = try #require(await world.app.settings.subscriptions().first)
        #expect(held.name == "Ett" && held.colorValue == 0x2E9E6B)
    }

    @Test func removalForgetsIt() async throws {
        let world = try await feedWorld()
        let cal = try await world.app.settings.addSubscription(feedAddress, name: "One", color: nil)
        try await world.app.settings.removeSubscription(cal)
        #expect(await world.commands("subscriptions.remove").map(\.params) == [["calendar": cal]])
        #expect(await world.app.settings.subscriptions().isEmpty)
    }

    @Test func aRefusedRemovalIsShown() async throws {
        let world = try await feedWorld()
        let cal = try await world.app.settings.addSubscription(feedAddress, name: "One", color: nil)
        await world.mail.changeCalendar { $0.failing["subscriptions.remove"] = "server_failed" }
        await #expect(throws: SubscriptionAddError.store) { try await world.app.settings.removeSubscription(cal) }
        #expect(await world.app.settings.subscriptions().count == 1)
    }
}
