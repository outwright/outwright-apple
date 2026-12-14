// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The models of the direct move (Bring my setup from another device, Move to another device) on
/// the engine's `setup.pair` and `setup.send`: what the owner sees at each step, and what goes back.
@MainActor @Suite struct DirectSetupModelTests {
    /// When the models take a code to be shown.
    nonisolated static let shown = Date(timeIntervalSince1970: 1_795_000_000)

    func receiver(_ fake: FakeSetup, restored: @escaping @MainActor () async -> Void = {}) async throws
        -> ReceiveSetupModel {
        ReceiveSetupModel(setup: try await SetupModelTests.model(fake), restored: restored, now: { Self.shown })
    }

    func sender(_ fake: FakeSetup, unlock: any DeviceUnlock = FakeUnlock(answer: true)) async throws -> SendSetupModel {
        SendSetupModel(client: try await fake.client(), unlock: unlock)
    }

    // MARK: Receiving

    @Test func receivingShowsTheCodeThenWhatComesThenTheReport() async throws {
        let fake = FakeSetup()
        let restored = Count()
        let receiver = try await receiver(fake) { restored.add() }
        await receiver.start()
        guard case .showing(let code, let expires) = receiver.state else {
            Issue.record("no code: \(receiver.state)")
            return
        }
        #expect(code == FakeSetup.shownCode)
        // The code is valid for the engine's five minutes.
        #expect(expires == Self.shown.addingTimeInterval(300))

        fake.arrive()
        try await waitUntil {
            if case .choosing = receiver.state { true } else { false }
        }
        let made = Date(timeIntervalSince1970: 1_795_168_800)
        #expect(receiver.origin == SetupOrigin(device: "Old phone", created: made))
        guard case .choosing(let preview) = receiver.state else { return }
        #expect(preview.items == FakeSetup.twoAccounts)

        receiver.setup.setIncluded("lee@example.org", false)
        await receiver.restoreChosen()
        try await waitUntil {
            if case .report = receiver.state { true } else { false }
        }
        #expect(receiver.state == .report(SetupReport(
            added: [SetupItem(kind: .account, label: "pat@example.org")],
            skipped: [SetupSkip(item: SetupItem(kind: .account, label: "lee@example.org"), reason: .leftOff)])))
        #expect(fake.state.answers == [EngineAnswer(text: "use", leaveOff: ["lee@example.org"])])
        try await waitUntil { restored.value == 1 }
    }

    /// Connected, the code goes: the owner confirms on the other device.
    @Test func aConnectedDeviceShowsWaiting() async throws {
        let fake = FakeSetup()
        fake.change { $0.holdAfterConnecting = true }
        let receiver = try await receiver(fake)
        await receiver.start()
        fake.arrive()
        try await waitUntil { receiver.state == .waiting }
        fake.change { $0.holdAfterConnecting = false }
        try await waitUntil { if case .choosing = receiver.state { true } else { false } }
        receiver.cancel()
    }

    @Test func leavingTheScreenEndsTheMove() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        await receiver.start()
        receiver.cancel()
        try await waitUntil { fake.state.cancelled == 1 }
    }

    @Test func aReceiverThatGoesEndsTheMove() async throws {
        let fake = FakeSetup()
        var receiver: ReceiveSetupModel? = try await receiver(fake)
        await receiver?.start()
        receiver = nil
        try await waitUntil { fake.state.cancelled == 1 }
    }

    /// A new code replaces the old one: the old move is ended, and what it still tells changes nothing.
    @Test func aNewCodeEndsTheOldMove() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        await receiver.start()
        await receiver.newCode()
        try await waitUntil { fake.state.cancelled == 1 }
        guard case .showing = receiver.state else {
            Issue.record("no new code: \(receiver.state)")
            return
        }
        #expect(await fake.engine.commands.filter { $0.command == "setup.pair" }.count == 2)
    }

    @Test(arguments: [
        ("timedOut", ReceiveSetupModel.Failure.expired), ("handshakeFailed", .handshake), ("spent", .spent),
        ("noNeighbours", .cannotListen), ("connectionLost", .lost)
    ])
    func whyNoDeviceCameIsToldApart(failure: String, shown: ReceiveSetupModel.Failure) async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        await receiver.start()
        fake.fail(failure)
        try await waitUntil { receiver.state == .failed(shown) }
    }

    @Test(arguments: [
        ("stopped", ReceiveSetupModel.Failure.stopped), ("unsupported", .newerVersion), ("timedOut", .lost),
        ("connectionLost", .lost)
    ])
    func whyAConnectedMoveEndedIsToldApart(failure: String, shown: ReceiveSetupModel.Failure) async throws {
        let fake = FakeSetup()
        fake.change { $0.failAfterConnecting = failure }
        let receiver = try await receiver(fake)
        await receiver.start()
        fake.arrive()
        try await waitUntil { receiver.state == .failed(shown) }
    }

    /// The steps the engine told are taken before the end is: a move that connected and then timed
    /// out is lost, never read as a code that expired, however the two are scheduled.
    @Test func theStepsAreTakenBeforeTheEnd() async throws {
        for _ in 0..<40 {
            let fake = FakeSetup()
            fake.change { $0.failAfterConnecting = "timedOut" }
            let receiver = try await receiver(fake)
            await receiver.start()
            fake.arrive()
            try await waitUntil { if case .failed = receiver.state { true } else { false } }
            #expect(receiver.state == .failed(.lost))
        }
    }

    /// The notifications ask comes after the report shows, once the move has ended.
    @Test func theNotificationsAskComesAfterTheReport() async throws {
        let fake = FakeSetup()
        let asked = SetupModelTests.Asked()
        let setup = SetupModel(
            client: try await fake.client(), unlock: FakeUnlock(answer: true),
            notices: SetupNotices(anyOn: { true }, ask: { asked.ask() }))
        let receiver = ReceiveSetupModel(setup: setup)
        await receiver.start()
        fake.arrive()
        try await waitUntil { if case .choosing = receiver.state { true } else { false } }
        #expect(asked.times == 0)
        await receiver.restoreChosen()
        try await waitUntil { asked.times == 1 }
        guard case .report = receiver.state else {
            Issue.record("no report: \(receiver.state)")
            return
        }
    }

    /// Accounts brought straight from another device with their notices on have push set up at once.
    @Test func aMoveSetsPushUpForAccountsThatNotify() async throws {
        let fake = FakeSetup()
        let pushed = SetupModelTests.Asked()
        let setup = SetupModel(
            client: try await fake.client(), unlock: FakeUnlock(answer: true),
            notices: SetupNotices(anyOn: { true }, ask: { true }, pushUp: { _ = pushed.ask() }))
        let receiver = ReceiveSetupModel(setup: setup)
        await receiver.start()
        fake.arrive()
        try await waitUntil { if case .choosing = receiver.state { true } else { false } }
        await receiver.restoreChosen()
        try await waitUntil { if case .report = receiver.state { true } else { false } }
        try await waitUntil { pushed.times == 1 }
    }

    // MARK: Sending

    @Test func sendingScansConfirmsAndSends() async throws {
        let fake = FakeSetup()
        fake.arrive()
        let sender = try await sender(fake)
        await sender.loadItems()
        #expect(sender.items == FakeSetup.twoAccounts)
        await sender.scanned(FakeSetup.receivingCode)
        #expect(sender.state == .confirm(device: "New phone", items: FakeSetup.twoAccounts))
        await sender.send()
        try await waitUntil { sender.state == .sent(device: "New phone") }
        #expect(fake.state.answers == [EngineAnswer(text: "use")])
        let sent = CommandRequest(command: "setup.send", params: ["code": FakeSetup.receivingCode])
        #expect(await fake.engine.commands.contains(sent))
    }

    /// While the engine looks for the device, the screen names it as the code does.
    @Test func connectingNamesTheDeviceInTheCode() async throws {
        let fake = FakeSetup()
        let sender = try await sender(fake)
        let scanning = Task { await sender.scanned(FakeSetup.receivingCode) }
        try await waitUntil { sender.state == .connecting(device: "Lee's iPad") }
        fake.arrive()
        await scanning.value
        sender.cancel()
    }

    /// A code pasted as text (from a Mac's `outwright setup pair`) goes as a scanned one, the white
    /// space a copy brings around it dropped.
    @Test func aPastedCodeIsReadAsAScannedOne() async throws {
        let fake = FakeSetup()
        fake.arrive()
        let sender = try await sender(fake)
        await sender.pasted("  \(FakeSetup.receivingCode)\n")
        #expect(sender.state == .confirm(device: "New phone", items: FakeSetup.twoAccounts))
        sender.cancel()
    }

    @Test(arguments: [
        ("not a code", SendSetupModel.Problem.notACode), (FakeSetup.sendingCode, .sendsToo),
        (FakeSetup.newerCode, .newerVersion)
    ])
    func aCodeNotToSendToSaysWhy(code: String, problem: SendSetupModel.Problem) async throws {
        let sender = try await sender(FakeSetup())
        await sender.scanned(code)
        #expect(sender.state == .wrongCode(problem))
        // Another code can be scanned at once.
        await sender.scanned(code)
        #expect(sender.state == .wrongCode(problem))
    }

    @Test func refusedUnlockSendsNothing() async throws {
        let fake = FakeSetup()
        fake.arrive()
        let sender = try await sender(fake, unlock: FakeUnlock(answer: false))
        await sender.scanned(FakeSetup.receivingCode)
        await sender.send()
        #expect(sender.state == .confirm(device: "New phone", items: FakeSetup.twoAccounts))
        #expect(fake.state.answers.isEmpty)
        sender.cancel()
        try await waitUntil { fake.state.answers == [EngineAnswer(text: "cancel")] }
    }

    @Test func anUnlockThatFailsEndsTheMoveWithAFailure() async throws {
        let fake = FakeSetup()
        fake.arrive()
        let sender = try await sender(fake, unlock: FakeUnlock(outcome: .failed))
        await sender.scanned(FakeSetup.receivingCode)
        await sender.send()
        #expect(sender.state == .failed(.unavailable))
        try await waitUntil { fake.state.answers == [EngineAnswer(text: "cancel")] }
    }

    @Test func cancelAtTheConfirmationStopsTheOtherDevice() async throws {
        let fake = FakeSetup()
        fake.arrive()
        let sender = try await sender(fake)
        await sender.scanned(FakeSetup.receivingCode)
        sender.cancel()
        #expect(sender.state == .scanning)
        try await waitUntil { fake.state.answers == [EngineAnswer(text: "cancel")] }
    }

    @Test func aCancelWhileConnectingEndsTheMove() async throws {
        let fake = FakeSetup()
        let sender = try await sender(fake)
        let scanning = Task { await sender.scanned(FakeSetup.receivingCode) }
        // Connecting shows before the command reaches the engine; a cancel then never asks for it
        // (EngineClient), so the cancel waits for the engine's first step: the job is running.
        try await waitUntil { sender.state == .connecting(device: "Lee's iPad") }
        sender.cancel()
        await scanning.value
        #expect(sender.state == .scanning)
        try await waitUntil { fake.state.cancelled == 1 }
    }

    @Test func aCancelDuringTheUnlockSendsNothing() async throws {
        let fake = FakeSetup()
        fake.arrive()
        let gate = Gate()
        let sender = try await sender(fake, unlock: gate)
        await sender.scanned(FakeSetup.receivingCode)
        let sending = Task { await sender.send() }
        try await waitUntil { gate.asked }
        sender.cancel()
        #expect(sender.state == .scanning)
        gate.open()
        await sending.value
        #expect(sender.state == .scanning)
        try await waitUntil { fake.state.answers == [EngineAnswer(text: "cancel")] }
    }

    @Test func theSenderWaitsForTheReceiverOnceTheSetupWent() async throws {
        let fake = FakeSetup()
        fake.arrive()
        fake.change { $0.failAfterSending = "stopped" }
        let sender = try await sender(fake)
        await sender.scanned(FakeSetup.receivingCode)
        await sender.send()
        try await waitUntil { sender.state == .failed(.stopped) }
    }

    @Test(arguments: [
        ("timedOut", SendSetupModel.Failure.notFound), ("noNeighbours", .notFound), ("handshakeFailed", .handshake)
    ])
    func aDeviceNotReachedIsToldApart(failure: String, shown: SendSetupModel.Failure) async throws {
        let fake = FakeSetup()
        let sender = try await sender(fake)
        let scanning = Task { await sender.scanned(FakeSetup.receivingCode) }
        try await waitUntil { if case .connecting = sender.state { true } else { false } }
        fake.fail(failure)
        await scanning.value
        #expect(sender.state == .failed(shown))
    }

    @Test(arguments: [
        ("tooLarge", SendSetupModel.Failure.cannotBeMade), ("malformed", .cannotBeMade), ("", .unavailable)
    ])
    func aSetupThatCannotBeMadeIsToldApart(failure: String, shown: SendSetupModel.Failure) async throws {
        let fake = FakeSetup()
        fake.arrive()
        fake.change { $0.exportFailure = failure }
        let sender = try await sender(fake)
        await sender.scanned(FakeSetup.receivingCode)
        await sender.send()
        try await waitUntil { sender.state == .failed(shown) }
    }
}

/// Counts from another task.
@MainActor final class Count {
    private(set) var value = 0
    func add() { value += 1 }
}
