// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI
import Testing

@testable import OutwrightUI

/// A build's alternative to push from the server, as the switch sees it.
@MainActor private final class FakeAlternative: PushAlternative {
    let offered: Bool
    let inUse: Bool

    init(offered: Bool = true, inUse: Bool = false) {
        self.offered = offered
        self.inUse = inUse
    }

    func offers(_ account: EngineAccount) -> Bool { offered }
    func isInUse(_ account: String) async -> Bool { inUse }
    func row(for account: EngineAccount) -> AnyView { AnyView(EmptyView()) }
}

/// When the Notifications switch shows the build's alternative to push from the server: wherever
/// push from the server is not on, and wherever the account already uses the alternative.
@MainActor @Suite struct PushAlternativeTests {
    private func model(
        _ world: NotificationsWorld, pushIncluded: Bool = true, alternative: FakeAlternative = FakeAlternative()
    ) throws -> NotificationsToggleModel {
        let account = try #require(world.app.engineAccounts.first { $0.id == world.anna })
        return NotificationsToggleModel(account: account, app: world.app, pushIncluded: pushIncluded, alternative: alternative)
    }

    @Test func pushNotOnShowsIt() async throws {
        let model = try model(try await NotificationsWorld.make())
        await model.load()
        #expect(model.showsAlternative)
    }

    @Test func pushThatFailedEarlierShowsItOnTheNextVisit() async throws {
        let world = try await NotificationsWorld.make { accounts, anna in accounts.enableFails[anna] = "push_not_set_up" }
        let first = try model(world)
        await first.load()
        await first.set(true)
        let next = try model(world)
        await next.load()
        #expect(next.showsAlternative)
    }

    @Test func serverRefusedShowsIt() async throws {
        let model = try model(try await NotificationsWorld.make { accounts, anna in accounts.enableFails[anna] = "push_refused" })
        await model.load()
        await model.set(true)
        #expect(model.showsAlternative)
    }

    @Test func droppedPushShowsIt() async throws {
        let model = try model(try await NotificationsWorld.make { accounts, anna in
            accounts.push[anna] = .init(addressDropped: true)
        })
        await model.load()
        #expect(model.message == .dropped)
        #expect(model.showsAlternative)
    }

    @Test func localFallbackShowsIt() async throws {
        let model = try model(try await NotificationsWorld.make { accounts, anna in accounts.push[anna] = .init(offered: false) })
        await model.load()
        await model.set(true)
        #expect(model.isLocal)
        #expect(model.showsAlternative)
    }

    @Test func pushOnHidesIt() async throws {
        let model = try model(try await NotificationsWorld.make())
        await model.load()
        await model.set(true)
        #expect(!model.showsAlternative)
    }

    @Test func inUseKeepsItWithPushOn() async throws {
        let model = try model(try await NotificationsWorld.make(), alternative: FakeAlternative(inUse: true))
        await model.load()
        await model.set(true)
        #expect(model.showsAlternative)
    }

    @Test func pushNotIncludedHidesIt() async throws {
        let model = try model(try await NotificationsWorld.make(), pushIncluded: false)
        await model.load()
        #expect(!model.showsAlternative)
    }

    @Test func inUseKeepsItWherePushIsNoLongerIncluded() async throws {
        let model = try model(try await NotificationsWorld.make(), pushIncluded: false, alternative: FakeAlternative(inUse: true))
        await model.load()
        #expect(model.showsAlternative)
    }

    @Test func notOfferedIsNeverShown() async throws {
        let model = try model(try await NotificationsWorld.make(), alternative: FakeAlternative(offered: false, inUse: true))
        await model.load()
        #expect(!model.showsAlternative)
    }
}
