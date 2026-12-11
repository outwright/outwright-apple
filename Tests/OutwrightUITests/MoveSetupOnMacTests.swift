// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// A setup move between a Mac and a phone: the Mac shows the code (it says whether the Mac sends or
/// receives) and the phone scans it; the Mac never scans.
@MainActor @Suite struct MoveSetupOnMacTests {
    /// When the models take a code to be shown.
    nonisolated static let shown = Date(timeIntervalSince1970: 1_795_000_000)

    private func sender(_ fake: FakeSetup) async throws -> SendSetupModel {
        SendSetupModel(client: try await fake.client(), unlock: FakeUnlock(answer: true), now: { Self.shown })
    }

    private func receiver(_ fake: FakeSetup) async throws -> ReceiveSetupModel {
        ReceiveSetupModel(setup: try await SetupModelTests.model(fake))
    }

    @Test func aMacNeverOffersToScan() {
        #expect(SendSetupView.way(for: .mac) == .showCode)
        #expect(SendSetupView.way(for: .phone) == .scan)
    }

    @Test func aMacMovingItsSetupAwayShowsASendingCode() async throws {
        let fake = FakeSetup()
        let sender = try await sender(fake)
        await sender.loadItems()
        await sender.showCode()
        guard case .showing(let code, let expires) = sender.state else {
            Issue.record("no code: \(sender.state)")
            return
        }
        #expect(code == FakeSetup.shownSendingCode)
        #expect(expires == Self.shown.addingTimeInterval(300))
        // The engine was asked for a code of its own, not to follow one.
        #expect(await fake.engine.commands.contains(CommandRequest(command: "setup.send")))

        fake.arrive()
        try await waitUntil { sender.state == .confirm(device: "New phone", items: FakeSetup.twoAccounts) }
        await sender.send()
        try await waitUntil { sender.state == .sent(device: "New phone") }
    }

    @Test func aMacReceivingASetupShowsAReceivingCode() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        await receiver.start()
        guard case .showing(let code, _) = receiver.state else {
            Issue.record("no code: \(receiver.state)")
            return
        }
        #expect(code == FakeSetup.shownCode)
        #expect(await fake.engine.commands.contains(CommandRequest(command: "setup.pair")))
        receiver.cancel()
    }

    @Test func aMacCodeThatTimesOutIsToldAsExpired() async throws {
        let fake = FakeSetup()
        let sender = try await sender(fake)
        await sender.showCode()
        fake.fail("timedOut")
        try await waitUntil { sender.state == .failed(.expired) }
    }

    /// The phone scanning the code a Mac shows when it sends brings the setup here.
    @Test func aPhoneScansASendingMacsCodeAndReceives() async throws {
        let fake = FakeSetup()
        fake.arrive()
        let receiver = try await receiver(fake)
        await receiver.scan(FakeSetup.shownSendingCode)
        guard case .choosing(let preview) = receiver.state else {
            Issue.record("not choosing: \(receiver.state)")
            return
        }
        #expect(preview.items == FakeSetup.twoAccounts)
        let scanned = CommandRequest(command: "setup.pair", params: ["code": FakeSetup.shownSendingCode])
        #expect(await fake.engine.commands.contains(scanned))
        await receiver.restoreChosen()
        try await waitUntil {
            if case .report = receiver.state { true } else { false }
        }
    }

    @Test(arguments: [
        ("not a code", ReceiveSetupModel.Failure.notACode), (FakeSetup.receivingCode, .receivesToo),
        (FakeSetup.newerCode, .newerCode)
    ])
    func aScannedCodeThatIsNotASendersIsToldApart(code: String, shown: ReceiveSetupModel.Failure) async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        await receiver.scan(code)
        #expect(receiver.state == .failed(shown))
    }

    // MARK: Scanning the Mac's code on the phone

    @Test func scanningCodeEndsTheOwnListenerAndNothingReplacesTheScanner() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        await receiver.start()
        receiver.beginScanning()
        #expect(receiver.state == .scanningCode)
        try await waitUntil { fake.state.cancelled == 1 }
        // The own code running out or being lost changes nothing on the scanner.
        fake.fail("timedOut")
        let ended = try #require(receiver.stoppedMove, "the scanner ended the own code's move")
        _ = try await finished(ended, "the own code's move ends")
        #expect(receiver.state == .scanningCode)
    }

    @Test func aNewCodeAfterScanningShowsTheCodeNotTheScanner() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        await receiver.start()
        receiver.beginScanning()
        await receiver.scan("not a code")
        #expect(receiver.state == .failed(.notACode))
        await receiver.start()
        if case .showing(let code, _) = receiver.state { #expect(code == FakeSetup.shownCode) } else {
            Issue.record("not showing: \(receiver.state)")
        }
        receiver.beginScanning()
        await receiver.start()
        if case .showing(let code, _) = receiver.state { #expect(code == FakeSetup.shownCode) } else {
            Issue.record("not showing: \(receiver.state)")
        }
    }

    @Test func scanningIsOnlyBegunFromAShownCode() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        receiver.beginScanning()
        #expect(receiver.state == .starting)
    }

    @Test func theDeviceNotFoundIsToldWhenNothingConnectedBeforeTheMoveEnded() async throws {
        for failure in ["timedOut", "connectionLost"] {
            let fake = FakeSetup()
            fake.fail(failure)
            let receiver = try await receiver(fake)
            await receiver.scan(FakeSetup.shownSendingCode)
            try await waitUntil { receiver.state == .failed(.notFound) }
        }
    }

    @Test func aDeviceThatDoesNotHoldTheScannedCodeIsToldAsAHandshake() async throws {
        let fake = FakeSetup()
        fake.fail("handshakeFailed")
        let receiver = try await receiver(fake)
        await receiver.scan(FakeSetup.shownSendingCode)
        try await waitUntil { receiver.state == .failed(.handshake) }
    }

    @Test func aConnectionLostAfterConnectingIsToldAsLost() async throws {
        let fake = FakeSetup()
        fake.arrive()
        fake.change { $0.failAfterConnecting = "connectionLost" }
        let receiver = try await receiver(fake)
        await receiver.scan(FakeSetup.shownSendingCode)
        try await waitUntil { receiver.state == .failed(.lost) }
    }

    @Test func aScanIsIgnoredWhileARestoreIsUnderWay() async throws {
        let fake = FakeSetup()
        fake.arrive()
        let receiver = try await receiver(fake)
        await receiver.scan(FakeSetup.shownSendingCode)
        await receiver.restoreChosen()
        #expect(receiver.state == .restoring)
        await receiver.scan(FakeSetup.shownSendingCode)
        #expect(receiver.state == .restoring || { if case .report = receiver.state { true } else { false } }())
        let coded = await fake.engine.commands.filter { $0.command == "setup.pair" && $0.params["code"] != nil }
        #expect(coded.count == 1)
    }

    /// Showing a code after a scan is the phone flow it was: the failures are told as on the side that shows.
    @Test func startingAfterAScanIsToldAsTheSideThatShowsTheCode() async throws {
        let fake = FakeSetup()
        let receiver = try await receiver(fake)
        await receiver.scan("not a code")
        await receiver.start()
        fake.fail("timedOut")
        try await waitUntil { receiver.state == .failed(.expired) }
    }

    // MARK: The sender

    @Test func aCodeIsNotMadeWhileAMoveRuns() async throws {
        let fake = FakeSetup()
        let sender = try await sender(fake)
        let scanning = Task { await sender.scanned(FakeSetup.receivingCode) }
        try await waitUntil { if case .connecting = sender.state { true } else { false } }
        await sender.showCode()
        #expect(await fake.engine.commands.filter { $0.command == "setup.send" && $0.params["code"] == nil }.isEmpty)
        sender.cancel()
        await scanning.value
    }

    @Test func aNewCodeComesAfterOneThatExpired() async throws {
        let fake = FakeSetup()
        let sender = try await sender(fake)
        await sender.showCode()
        fake.fail("timedOut")
        try await waitUntil { sender.state == .failed(.expired) }
        fake.change { $0.failure = nil }
        sender.scanAgain()
        #expect(sender.state == .scanning)
        await sender.showCode()
        if case .showing(let code, _) = sender.state { #expect(code == FakeSetup.shownSendingCode) } else {
            Issue.record("no new code: \(sender.state)")
        }
        sender.cancel()
    }

    @Test func aMacThatCannotListenIsToldSo() async throws {
        let fake = FakeSetup()
        let sender = try await sender(fake)
        await sender.showCode()
        fake.fail("noNeighbours")
        try await waitUntil { sender.state == .failed(.cannotListen) }
    }

    @Test func aWrongPastedCodeShowsItsProblem() async throws {
        let sender = try await sender(FakeSetup())
        await sender.pasted("  nonsense \n")
        #expect(sender.state == .wrongCode(.notACode))
        #expect(SendSetupView.problem(of: sender.state) == .notACode)
    }

    // MARK: The shutter

    @Test func onlyOnePhotoIsInFlight() {
        var shutter = PhotoShutter()
        let first = shutter.press()
        let second = shutter.press()
        let outcome = shutter.finished(photo: true)
        let third = shutter.press()
        #expect(first && !second && third)
        #expect(outcome == .deliver)
    }

    @Test func aPhotoThatDidNotComeIsAFailureThatCanBeRetried() {
        var shutter = PhotoShutter()
        let pressed = shutter.press()
        let outcome = shutter.finished(photo: false)
        #expect(pressed)
        #expect(outcome == .fail)
        #expect(shutter.phase == .failed)
        let again = shutter.press()
        #expect(again)
    }
}
