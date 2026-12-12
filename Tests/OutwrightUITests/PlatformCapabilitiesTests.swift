// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightHandover
import Testing

@testable import OutwrightUI

/// Counts how often the old setup is read.
private final class CountingReader: OldSetupReading, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    var count: Int { lock.withLock { reads } }

    func readOldSetup() throws(HandoverError) -> OldSetup? {
        lock.withLock { reads += 1 }
        return nil
    }

    func removeOldSetup() throws(HandoverError) {}
}

@MainActor @Suite struct PlatformCapabilitiesTests {
    @Test func theCameraAccessFollowsWhatTheSystemSays() {
        #expect(CameraAccess.known(hasCamera: false, status: .authorized) == .absent)
        #expect(CameraAccess.known(hasCamera: true, status: .authorized) == .allowed)
        #expect(CameraAccess.known(hasCamera: true, status: .denied) == .refused)
        #expect(CameraAccess.known(hasCamera: true, status: .restricted) == .refused)
        // Not asked yet: the owner is asked, nothing is decided here.
        #expect(CameraAccess.known(hasCamera: true, status: .notDetermined) == nil)
    }

    /// A model is the phone's unless its app says otherwise.
    @Test func aModelIsThePhonesUnlessToldOtherwise() async throws {
        let world = try await MailWorld.make()
        #expect(world.app.capabilities == .phone)
    }

    @Test func aModelWithMacCapabilitiesNeverStartsAHandover() async throws {
        let reader = CountingReader()
        let world = try await MailWorld.make(starts: false) { app in
            app.capabilities = .mac
            app.handover.reader = reader
        }
        await world.app.startEngine()
        await world.app.handover.run()
        #expect(reader.count == 0)
    }

    @Test func aMacModelWithAReaderHasNoHandoverOutstanding() async throws {
        let world = try await MailWorld.make(starts: false) { app in
            app.capabilities = .mac
            app.handover.reader = CountingReader()
        }
        #expect(!world.app.handover.outstanding)
        #expect(!world.app.engineStartedAgainOnResume)
    }

    @Test func aPhoneModelWithAReaderHasHandoverOutstanding() async throws {
        let world = try await MailWorld.make(starts: false) { app in app.handover.reader = CountingReader() }
        #expect(world.app.handover.outstanding)
    }

    @Test func aPhoneModelReadsTheHandover() async throws {
        let reader = CountingReader()
        let world = try await MailWorld.make { app in app.handover.reader = reader }
        await world.app.handover.run()
        #expect(reader.count > 0)
    }

    @Test func aModelWithMacCapabilitiesNeverRegistersPush() async throws {
        let world = try await MailWorld.make(starts: false) { app in app.capabilities = .mac }
        await world.app.startEngine()
        await world.app.push.pushTokenArrived(Data([1, 2, 3]))
        let renewed = await world.app.push.renewPush()
        await world.app.push.renewPushIfDue()
        #expect(!renewed)
        #expect(await world.commands("push.token").isEmpty)
        #expect(await world.commands("push.renew").isEmpty)
    }

    /// The token's arrival renews push when no renewal finished yet this launch: one asked for before
    /// it (the app coming to the front first) could set nothing up.
    @Test func theTokensArrivalRenewsPushWhenNoneFinishedYet() async throws {
        let world = try await NotificationsWorld.make()
        await world.app.push.pushTokenArrived(Data([1, 2, 3]))
        #expect(await world.world.commands("push.renew").count == 1)
        await world.app.push.pushTokenArrived(Data([1, 2, 3]))
        #expect(await world.world.commands("push.renew").count == 1)
    }

    @Test func aPhoneModelHandsOverThePushToken() async throws {
        let world = try await MailWorld.make()
        await world.app.push.pushTokenArrived(Data([1, 2, 3]))
        #expect(await world.commands("push.token").count == 1)
    }
}
