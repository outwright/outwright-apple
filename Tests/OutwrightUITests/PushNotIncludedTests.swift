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
    private func world(
        included: Bool?, pushed: Bool = true, refuse: Bool = false, includedFails: Bool = false,
        localRefused: Bool = false
    ) async throws -> NotificationsWorld {
        let world = try await NotificationsWorld.make { accounts, anna in
            accounts.push[anna] = .init(enabled: pushed)
            if localRefused { accounts.refusedSettings["notifications.\(anna)"] = "storage" }
            if refuse { accounts.failing["push.disable"] = "push_refused" }
            if includedFails { accounts.failing["push.included"] = "storage" }
        }
        world.app.modules.offering = included.map { FakeOffering(pushIncluded: $0) }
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

    /// When the Notifications switch could not be kept on, push stays, so the account is never left
    /// with neither.
    @Test func failingLocalSwitchLeavesPushOn() async throws {
        let world = try await world(included: false, localRefused: true)
        #expect(await world.pushOn())
        #expect(await world.world.commands("push.disable").isEmpty)
    }

    /// The engine is told whether push is included, so its renewal sets push up again only where it is.
    @Test func theEngineIsToldWhetherPushIsIncluded() async throws {
        let without = try await world(included: false)
        #expect(await without.mail.accountsFake.pushIncluded == "no")
        let with = try await world(included: true)
        #expect(await with.mail.accountsFake.pushIncluded == "yes")
    }

    /// A build with no offering includes everything: the engine is told push is included.
    @Test func noOfferingTellsTheEngineItIsIncluded() async throws {
        let world = try await world(included: nil)
        #expect(await world.mail.accountsFake.pushIncluded == "yes")
    }

    /// When the engine could not keep whether push is included, nothing is moved this launch: the
    /// engine's renewal would otherwise set up again what is switched off here.
    @Test func nothingMovesWhenTheEngineCouldNotBeTold() async throws {
        let world = try await world(included: false, includedFails: true)
        #expect(await world.pushOn())
        #expect(await world.world.commands("push.disable").isEmpty)
    }

    /// A renewal before the engine was told push is included (the app coming to the front at
    /// launch) restored nothing: push is renewed again right after it is told.
    @Test func pushIsRenewedOnceTheEngineIsTold() async throws {
        let world = try await NotificationsWorld.make()
        world.app.modules.offering = FakeOffering(pushIncluded: true)
        await world.app.push.renewPush()
        #expect(await world.world.commands("push.renew").count == 1)
        await world.app.push.movePushToLocalWhereNotIncluded()
        #expect(await world.world.commands("push.renew").count == 2)
    }

    /// Renewals this launch: the app coming to the front renews, then the engine is told whether
    /// push is included.
    private func launch(_ world: NotificationsWorld) async -> Int {
        let before = await world.world.commands("push.renew").count
        await world.app.push.renewPush()
        await world.app.push.movePushToLocalWhereNotIncluded()
        return await world.world.commands("push.renew").count - before
    }

    /// Told as the engine already held it, what the launch's renewal set up was right: push is
    /// not renewed again (#306).
    @Test func pushIsNotRenewedAgainWhenTheEngineAnswersUnchanged() async throws {
        let world = try await NotificationsWorld.make { accounts, _ in accounts.pushIncluded = "yes" }
        world.app.modules.offering = FakeOffering(pushIncluded: true)
        #expect(await launch(world) == 1)
    }

    /// Told otherwise than the engine held, the launch's renewal set nothing up: renewed again.
    @Test func pushIsRenewedWhenTheEngineAnswersChanged() async throws {
        let world = try await NotificationsWorld.make { accounts, _ in accounts.pushIncluded = "no" }
        world.app.modules.offering = FakeOffering(pushIncluded: true)
        #expect(await launch(world) == 2)
    }

    /// An engine older than the answer's `changed` (the Mac's daemon) is renewed again, as before.
    @Test func pushIsRenewedWhenTheEngineDoesNotSayWhetherItChanged() async throws {
        let world = try await NotificationsWorld.make { accounts, _ in
            accounts.pushIncluded = "yes"
            accounts.includedAnswersChanged = false
        }
        world.app.modules.offering = FakeOffering(pushIncluded: true)
        #expect(await launch(world) == 2)
    }

    /// An engine whose store started afresh (a rebuilt or new home) since the app last told it has
    /// forgotten: renewed again, whatever the app told before.
    @Test func pushIsRenewedWhenTheEngineForgotWhatItWasTold() async throws {
        let world = try await NotificationsWorld.make()
        world.app.modules.offering = FakeOffering(pushIncluded: true)
        _ = await launch(world)
        await world.mail.changeAccounts { $0.pushIncluded = nil }
        #expect(await launch(world) == 2)
    }

    @Test func accountWithoutPushIsLeft() async throws {
        let world = try await world(included: false, pushed: false)
        #expect(await world.switched() == nil)
        #expect(await world.world.commands("push.disable").isEmpty)
    }
}
