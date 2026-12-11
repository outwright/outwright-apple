// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The receiving screen when the app went to the background, a Contacts ask follows, or the other
/// device leaves while the owner is asked.
@MainActor @Suite struct DirectSetupEdgeTests {
    func receiver(_ fake: FakeSetup, phoneContacts: SetupPhoneContacts = .none, notices: SetupNotices = .none)
        async throws -> ReceiveSetupModel {
        ReceiveSetupModel(
            setup: try await SetupModelTests.model(fake, notices: notices, phoneContacts: phoneContacts))
    }

    func choosing(_ receiver: ReceiveSetupModel, _ fake: FakeSetup) async throws {
        await receiver.start()
        fake.arrive()
        try await waitUntil { if case .choosing = receiver.state { true } else { false } }
    }

    /// iOS may end the listening while the app is in the background: coming back shows a new code.
    @Test func comingBackFromTheBackgroundShowsANewCode() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        await receiver.start()
        await receiver.cameBackFromBackground()
        try await waitUntil { fake.state.cancelled == 1 }
        guard case .showing = receiver.state else {
            Issue.record("no code: \(receiver.state)")
            return
        }
        #expect(await fake.engine.commands.filter { $0.command == "setup.pair" }.count == 2)
    }

    /// A listening lost before any device connected is replaced on return, as nobody used the code.
    @Test func aListenerLostWhileAwayIsReplacedOnReturn() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        await receiver.start()
        fake.fail("connectionLost")
        try await waitUntil { receiver.state == .failed(.lost) }
        fake.change { $0.failure = nil }
        await receiver.cameBackFromBackground()
        guard case .showing = receiver.state else {
            Issue.record("no new code: \(receiver.state)")
            return
        }
    }

    /// A move lost after a device connected stays reported on return: only an untouched code is replaced.
    @Test func aTransferLostWhileAwayStaysReported() async throws {
        let fake = FakeSetup()
        fake.change { $0.failAfterConnecting = "connectionLost" }
        let receiver = try await receiver(fake)
        await receiver.start()
        fake.arrive()
        try await waitUntil { receiver.state == .failed(.lost) }
        await receiver.cameBackFromBackground()
        #expect(receiver.state == .failed(.lost))
    }

    /// Contacts refused after the report showed: the report says which accounts no longer save to
    /// the phone, and the notifications ask comes after the Contacts one.
    @Test func aRefusedContactsAskUpdatesTheReport() async throws {
        let fake = FakeSetup()
        fake.change { $0.savesContactsToPhone = ["pat@example.org"] }
        let contacts = SetupModelTests.PhoneContacts(allows: false)
        let asked = SetupModelTests.Asked()
        let receiver = try await receiver(
            fake, phoneContacts: contacts.setup, notices: SetupNotices(anyOn: { true }, ask: { asked.ask() }))
        try await choosing(receiver, fake)
        await receiver.restoreChosen()
        let pat = SetupItem(kind: .account, label: "pat@example.org")
        try await waitUntil { asked.times == 1 }
        #expect(contacts.asked == 1)
        #expect(receiver.state == .report(SetupReport(
            added: FakeSetup.twoAccounts, phoneContactsOff: [pat], savesContactsToPhone: [pat])))
    }

    /// The list shows even with nothing that differs (its accounts have switches); the button
    /// restores without a question.
    @Test func noDifferenceShowsTheListThenRestoresWithoutAsking() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        try await choosing(receiver, fake)
        #expect(receiver.setup.question == nil)
        await receiver.restoreChosen()
        try await waitUntil { if case .report = receiver.state { true } else { false } }
        #expect(fake.state.asked == ["list"])
    }

    @Test func aDifferenceIsAskedBeforeRestoring() async throws {
        let fake = FakeSetup()
        fake.change { $0.differences = [SetupDifferenceChoiceTests.password] }
        let receiver = try await receiver(fake)
        try await choosing(receiver, fake)
        await receiver.restoreChosen()
        #expect(receiver.state == .restoring)
        try await waitUntil { receiver.setup.question?.kind == .accountSecret }
        receiver.setup.answer(useOther: true)
        try await waitUntil { if case .report = receiver.state { true } else { false } }
        guard case .report(let report) = receiver.state else { return }
        #expect(report.replaced == [SetupItem(kind: .account, label: "pat@example.org")])
    }

    /// Leaving while the list is up tells the engine to stop: nothing is brought here.
    @Test func cancelWhileChoosingStopsTheMove() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        try await choosing(receiver, fake)
        receiver.cancel()
        try await waitUntil { fake.state.answers == [EngineAnswer(text: "cancel")] }
    }

    /// The other device stops while the list is up: nothing is restored, and the screen says so.
    @Test func aStopWhileChoosingRestoresNothing() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        try await choosing(receiver, fake)
        fake.fail("stopped")
        try await waitUntil { receiver.state == .failed(.stopped) }
        #expect(receiver.setup.question == nil)
    }

    /// The other device stops while a question is up: the question goes, nothing is restored, and
    /// the screen says the other device stopped.
    @Test func otherDeviceLeavingDuringQuestions() async throws {
        let fake = FakeSetup()
        fake.change { $0.differences = [SetupDifferenceChoiceTests.password] }
        let receiver = try await receiver(fake)
        try await choosing(receiver, fake)
        await receiver.restoreChosen()
        try await waitUntil { receiver.setup.question != nil }
        fake.fail("connectionLost")
        try await waitUntil { receiver.state == .failed(.lost) }
        #expect(receiver.setup.question == nil)
    }
}
