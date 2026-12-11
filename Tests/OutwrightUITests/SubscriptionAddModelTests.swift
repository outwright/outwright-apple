// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

@MainActor @Suite struct SubscriptionAddModelTests {
    @Test func checkFillsNameFromFeed() async throws {
        let world = try await feedWorld()
        let model = SubscriptionAddModel(app: world.app)
        model.address = feedAddress
        await model.check()
        #expect(model.state == .checked(SubscriptionPreview(name: "Work", events: 3)))
        #expect(model.name == "Work")
        model.name = "Jobb"
        await model.check()
        #expect(model.name == "Jobb")
    }

    @Test func checkShowsFailure() async throws {
        let world = try await feedWorld()
        let model = SubscriptionAddModel(app: world.app)
        model.address = "ftp://example.org/c.ics"
        await model.check()
        #expect(model.state == .failed(.badAddress))
    }

    @Test func saveNeedsACheck() async throws {
        let world = try await feedWorld()
        let model = SubscriptionAddModel(app: world.app)
        model.address = feedAddress
        model.name = "Work"
        #expect(await model.save() == nil)
        #expect(await world.app.settings.subscriptions().isEmpty)
        await model.check()
        #expect(await model.save() != nil)
        #expect(await world.app.settings.subscriptions().count == 1)
    }

    @Test func editingAddressResetsCheck() async throws {
        let world = try await feedWorld()
        let model = SubscriptionAddModel(app: world.app)
        model.address = feedAddress
        await model.check()
        model.address = feedAddress + "x"
        #expect(model.state == .editing)
    }

    @Test func addressChangedDuringCheckNeedsANewCheck() async throws {
        let world = try await feedWorld()
        await world.mail.hold("subscriptions.preview")
        let model = SubscriptionAddModel(app: world.app)
        model.address = feedAddress
        let checking = Task { await model.check() }
        try await world.mail.whenHeld("subscriptions.preview")
        model.address = feedAddress + "b"
        await world.mail.release("subscriptions.preview")
        await checking.value
        #expect(model.state == .editing)
        #expect(await model.save() == nil)
    }
}
