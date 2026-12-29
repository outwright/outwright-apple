// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing

@testable import OutwrightUI

private let pat = SetupItem(kind: .account, label: "pat@example.org")
private let lee = SetupItem(kind: .account, label: "lee@example.org")
private let secretDifference = FakeSetup.Difference(kind: "accountSecret", account: "pat@example.org", id: "secret:pat")

/// A setup keeper, keeping as told.
@MainActor private final class Keeper: SetupKeeping {
    var keepsSetup = false
    var available = true
    var refuses: String?
    func refusedPairing(_ code: String) -> AnyView? { code == refuses ? AnyView(EmptyView()) : nil }
}

/// Moving the setup over the network from either side: the code, the confirmation, what comes, the
/// report, adding a device to the vault, and what Settings offers for it.
@MainActor @Suite struct SetupNetworkScenarioTests {
    private func model(_ fake: FakeSetup, notices: SetupNotices = .none, phoneContacts: SetupPhoneContacts = .none)
        async throws -> SetupModel {
        SetupModel(
            client: try await fake.client(), unlock: FakeUnlock(answer: true), notices: notices,
            phoneContacts: phoneContacts)
    }

    nonisolated private static let shown = Date(timeIntervalSince1970: 1_795_000_000)

    private func receiver(_ fake: FakeSetup, notices: SetupNotices = .none, restored: @escaping @MainActor () async -> Void = {})
        async throws -> ReceiveSetupModel {
        ReceiveSetupModel(setup: try await model(fake, notices: notices), restored: restored, now: { Self.shown })
    }

    /// A sender adding the device to the vault on here (`adds`), or moving the setup.
    private func sender(_ fake: FakeSetup, unlock: any DeviceUnlock = FakeUnlock(answer: true), adds: Bool = true)
        async throws -> SendSetupModel {
        SendSetupModel(client: try await fake.client(), unlock: unlock, addsDevice: { adds }, now: { Self.shown })
    }

    private func choosing(_ receiver: ReceiveSetupModel, _ fake: FakeSetup) async throws {
        await receiver.start()
        fake.arrive()
        try await waitUntil("choosing") { if case .choosing = receiver.state { true } else { false } }
    }

    private func inReport(_ receiver: ReceiveSetupModel) async throws {
        try await waitUntil("the report") { if case .report = receiver.state { true } else { false } }
    }

    /// What the setup screens told the usage statistics of each pairing.
    @MainActor private final class PairingOutcomes {
        var sent: [UsagePairing.Outcome] = []
        var received: [UsagePairing] = []
    }

    @Test(.scenario) func movingOverTheNetwork() async throws {
        try await step("receiving shows the code, waits for the owner on the other device, then what comes, then the report") {
            let fake = FakeSetup()
            fake.change { $0.holdAfterConnecting = true }
            let restored = Count()
            let notified = SetupAsked()
            let receiver = try await receiver(fake, notices: SetupNotices(anyOn: { true }, ask: { notified.ask() })) { restored.add() }
            await receiver.start()
            guard case .showing(let code, let expires) = receiver.state else {
                Issue.record("no code: \(receiver.state)")
                return
            }
            #expect(code == FakeSetup.shownCode && expires == Self.shown.addingTimeInterval(300))
            fake.arrive()
            // Connected: nothing new shows until the code is asked or what comes, and the code is not replaced.
            try await waitUntil("connected") { receiver.connected }
            guard case .showing = receiver.state else {
                Issue.record("not still on the code: \(receiver.state)")
                return
            }
            await receiver.cameBackFromBackground()
            #expect(await fake.engine.commands.filter { $0.command == "setup.pair" }.count == 1)
            fake.change { $0.holdAfterConnecting = false }
            try await waitUntil("choosing") { if case .choosing = receiver.state { true } else { false } }
            #expect(receiver.origin == SetupOrigin(device: "Old phone", created: Date(timeIntervalSince1970: 1_795_168_800)))
            guard case .choosing(let preview) = receiver.state else { return }
            #expect(preview.items == FakeSetup.twoAccounts && notified.times == 0)
            receiver.setup.setIncluded("lee@example.org", false)
            await receiver.restoreChosen()
            try await inReport(receiver)
            #expect(receiver.state == .report(SetupReport(added: [pat], skipped: [SetupSkip(item: lee, reason: .leftOff)])))
            #expect(fake.state.answers == [EngineAnswer(text: "use", leaveOff: ["lee@example.org"])])
            try await waitUntil("restored told") { restored.value == 1 && notified.times == 1 }
        }
        try await step("a difference is asked before restoring, and the other device leaving ends the questions") {
            let fake = FakeSetup()
            fake.change { $0.differences = [secretDifference] }
            let receiver = try await receiver(fake)
            try await choosing(receiver, fake)
            await receiver.restoreChosen()
            #expect(receiver.state == .restoring)
            try await waitUntil("the question") { receiver.setup.question?.kind == .accountSecret }
            receiver.setup.answer(useOther: true)
            try await inReport(receiver)
            guard case .report(let report) = receiver.state else { return }
            #expect(report.replaced == [pat])

            let leaving = FakeSetup()
            leaving.change { $0.differences = [secretDifference] }
            let other = try await self.receiver(leaving)
            try await choosing(other, leaving)
            await other.restoreChosen()
            try await waitUntil("a question") { other.setup.question != nil }
            leaving.fail("connectionLost")
            try await waitUntil("lost") { other.state == .failed(.lost) }
            #expect(other.setup.question == nil)
        }
        try await step("leaving the screen, a new code, a receiver that goes, or a cancel while choosing ends the move") {
            let fake = FakeSetup()
            let first = try await receiver(fake)
            await first.start()
            first.cancel()
            try await waitUntil("cancelled") { fake.state.cancelled == 1 }
            let again = try await receiver(fake)
            await again.start()
            await again.newCode()
            try await waitUntil("old move ended") { fake.state.cancelled == 2 }
            guard case .showing = again.state else {
                Issue.record("no new code: \(again.state)")
                return
            }
            var gone: ReceiveSetupModel? = try await receiver(fake)
            await gone?.start()
            gone = nil
            try await waitUntil("a receiver that went ended its move") { fake.state.cancelled == 3 }
            let choosingFake = FakeSetup()
            let choosing = try await receiver(choosingFake)
            try await self.choosing(choosing, choosingFake)
            choosing.cancel()
            try await waitUntil("answered cancel") { choosingFake.state.answers == [EngineAnswer(text: "cancel")] }
        }
        try await step("why no device came, and why a connected move ended, is told apart, the other device that stopped waiting for the choice too") {
            for (failure, shown) in [
                ("timedOut", ReceiveSetupModel.Failure.expired), ("handshakeFailed", .handshake), ("spent", .spent),
                ("noNeighbours", .cannotListen), ("connectionLost", .lost)
            ] {
                let fake = FakeSetup()
                let receiver = try await receiver(fake)
                await receiver.start()
                fake.fail(failure)
                try await waitUntil("failed \(failure)") { receiver.state == .failed(shown) }
            }
            for (failure, shown) in [
                ("stopped", ReceiveSetupModel.Failure.stopped), ("unsupported", .newerVersion), ("timedOut", .lost),
                ("connectionLost", .lost)
            ] {
                let fake = FakeSetup()
                fake.change { $0.failAfterConnecting = failure }
                let receiver = try await receiver(fake)
                await receiver.start()
                fake.arrive()
                try await waitUntil("failed after connecting \(failure)") { receiver.state == .failed(shown) }
            }
            let stopped = FakeSetup()
            let choosing = try await receiver(stopped)
            try await self.choosing(choosing, stopped)
            stopped.fail("stopped")
            try await waitUntil("stopped") { choosing.state == .failed(.stopped) }
            #expect(choosing.setup.question == nil)
            // The other device's wait for the choice ran out: said only then.
            let waited = FakeSetup()
            let slow = try await receiver(waited)
            try await self.choosing(slow, waited)
            waited.fail("connectionLost")
            try await waitUntil("stopped waiting") { slow.state == .failed(.stoppedWaiting) }
        }
        try await step("coming back from the background shows a new code unless the transfer was lost") {
            let fake = FakeSetup()
            let receiver = try await receiver(fake)
            await receiver.start()
            await receiver.cameBackFromBackground()
            try await waitUntil("old move ended") { fake.state.cancelled == 1 }
            #expect(await fake.engine.commands.filter { $0.command == "setup.pair" }.count == 2)
            fake.fail("connectionLost")
            try await waitUntil("lost") { receiver.state == .failed(.lost) }
            fake.change { $0.failure = nil }
            await receiver.cameBackFromBackground()
            guard case .showing = receiver.state else {
                Issue.record("no new code: \(receiver.state)")
                return
            }
            let transfer = FakeSetup()
            transfer.change { $0.failAfterConnecting = "connectionLost" }
            let lost = try await self.receiver(transfer)
            await lost.start()
            transfer.arrive()
            try await waitUntil("lost") { lost.state == .failed(.lost) }
            await lost.cameBackFromBackground()
            #expect(lost.state == .failed(.lost))
        }
        try await step("refused contacts access updates the report") {
            let fake = FakeSetup()
            fake.change { $0.savesContactsToPhone = ["pat@example.org"] }
            let contacts = SetupPhoneContactsDouble(allows: false)
            let notified = SetupAsked()
            let setup = try await model(fake, notices: SetupNotices(anyOn: { true }, ask: { notified.ask() }), phoneContacts: contacts.setup)
            let receiver = ReceiveSetupModel(setup: setup)
            try await choosing(receiver, fake)
            await receiver.restoreChosen()
            try await waitUntil("asked about notifications") { notified.times == 1 }
            #expect(contacts.asked == 1)
            #expect(receiver.state == .report(SetupReport(added: FakeSetup.twoAccounts, phoneContactsOff: [pat], savesContactsToPhone: [pat])))
        }
        try await step("adding a device scans and sends with nothing more to confirm and no unlock of its own (the vault's signature asks the owner), a pasted code reads as a scanned one, and a code not to send to says why") {
            let fake = FakeSetup()
            fake.arrive()
            let unlock = QueuedUnlock([.unlocked])
            let sender = try await sender(fake, unlock: unlock)
            await sender.scanned(FakeSetup.receivingCode)
            try await waitUntil("sent") { sender.state == .sent(device: "New phone") }
            #expect(unlock.asks == 0)
            #expect(fake.state.answers == [EngineAnswer(text: "use")])
            #expect(await fake.engine.commands.contains(CommandRequest(command: "setup.send", params: ["code": FakeSetup.receivingCode])))
            // The vault's signature declined goes back to the start, as a refused unlock did.
            let declining = FakeSetup()
            declining.arrive()
            declining.change { $0.presenceAfterUse = true }
            let refusing = SendSetupModel(
                client: try await declining.client(), unlock: FakeUnlock(answer: true), addsDevice: { true },
                others: { _ in EngineAnswer(text: "cancel") }, now: { Self.shown })
            await refusing.scanned(FakeSetup.receivingCode)
            try await waitUntil("the move ended") { refusing.state != .connecting(device: "Lee's iPad") && refusing.state != .sending }
            #expect(refusing.state == .scanning)
            let pasted = try await self.sender(fake)
            await pasted.pasted("  \(FakeSetup.receivingCode)\n")
            try await waitUntil("sent") { pasted.state == .sent(device: "New phone") }
            for (code, problem) in [
                ("not a code", SendSetupModel.Problem.notACode), (FakeSetup.sendingCode, .sendsToo), (FakeSetup.newerCode, .newerVersion)
            ] {
                let wrong = try await self.sender(FakeSetup())
                await wrong.scanned(code)
                #expect(wrong.state == .wrongCode(problem))
                await wrong.scanned(code)
                #expect(wrong.state == .wrongCode(problem), "another code can be scanned at once")
            }
            let junk = try await self.sender(FakeSetup())
            await junk.pasted("  nonsense \n")
            #expect(SendSetupView.problem(of: junk.state) == .notACode)
        }
        try await step("moving the setup, sending lists what goes, asks to confirm it with the list and unlocks on Send; a refused unlock stays on the confirmation, a failed one ends, and a cancel there stops the move") {
            let fake = FakeSetup()
            fake.arrive()
            let unlock = QueuedUnlock([.refused, .unlocked])
            let mover = try await sender(fake, unlock: unlock, adds: false)
            await mover.loadItems()
            #expect(mover.items == FakeSetup.twoAccounts)
            await mover.scanned(FakeSetup.receivingCode)
            #expect(mover.state == .confirm(device: "New phone", items: FakeSetup.twoAccounts))
            #expect(unlock.asks == 0)
            await mover.send()
            #expect(mover.state == .confirm(device: "New phone", items: FakeSetup.twoAccounts) && fake.state.answers.isEmpty)
            await mover.send()
            try await waitUntil("sent") { mover.state == .sent(device: "New phone") }
            #expect(fake.state.answers == [EngineAnswer(text: "use")])

            let failing = FakeSetup()
            failing.arrive()
            let unavailable = try await sender(failing, unlock: FakeUnlock(outcome: .failed), adds: false)
            await unavailable.scanned(FakeSetup.receivingCode)
            await unavailable.send()
            #expect(unavailable.state == .failed(.unavailable))
            try await waitUntil("answered cancel") { failing.state.answers == [EngineAnswer(text: "cancel")] }

            let stopping = FakeSetup()
            stopping.arrive()
            let cancelled = try await sender(stopping, adds: false)
            await cancelled.scanned(FakeSetup.receivingCode)
            #expect(cancelled.state == .confirm(device: "New phone", items: FakeSetup.twoAccounts))
            cancelled.cancel()
            #expect(cancelled.state == .scanning)
            try await waitUntil("answered cancel") { stopping.state.answers == [EngineAnswer(text: "cancel")] }
        }
        try await step("a cancel while connecting stops the move") {
            let connecting = FakeSetup()
            let waiting = try await self.sender(connecting)
            let scanning = Task { await waiting.scanned(FakeSetup.receivingCode) }
            try await waitUntil("connecting") { waiting.state == .connecting(device: "Lee's iPad") }
            await waiting.showCode()
            #expect(await connecting.engine.commands.filter { $0.command == "setup.send" && $0.params["code"] == nil }.isEmpty)
            waiting.cancel()
            try await finished(scanning).get()
            #expect(waiting.state == .scanning)
            try await waitUntil("move ended") { connecting.state.cancelled == 1 }
        }
        try await step("a device not reached, a setup that cannot be made and a receiver that stops are told apart") {
            for (failure, shown) in [("timedOut", SendSetupModel.Failure.notFound), ("noNeighbours", .notFound), ("handshakeFailed", .handshake)] {
                let fake = FakeSetup()
                let sender = try await self.sender(fake)
                let scanning = Task { await sender.scanned(FakeSetup.receivingCode) }
                try await waitUntil("connecting") { if case .connecting = sender.state { true } else { false } }
                fake.fail(failure)
                try await finished(scanning).get()
                #expect(sender.state == .failed(shown), "\(failure)")
            }
            for (failure, shown) in [("tooLarge", SendSetupModel.Failure.cannotBeMade), ("malformed", .cannotBeMade), ("", .unavailable)] {
                let fake = FakeSetup()
                fake.arrive()
                fake.change { $0.exportFailure = failure }
                let sender = try await self.sender(fake)
                await sender.scanned(FakeSetup.receivingCode)
                try await waitUntil("failed \(failure)") { sender.state == .failed(shown) }
            }
            let stops = FakeSetup()
            stops.arrive()
            stops.change { $0.failAfterSending = "stopped" }
            let sender = try await self.sender(stops)
            await sender.scanned(FakeSetup.receivingCode)
            try await waitUntil("stopped") { sender.state == .failed(.stopped) }
        }
        try await step("adding a device the engine refuses tells the keeper's screen why") {
            let fake = FakeSetup()
            fake.arrive()
            fake.change { $0.refuseSend = "plus_required" }
            let sender = try await self.sender(fake)
            await sender.scanned(FakeSetup.receivingCode)
            try await waitUntil("refused") { sender.refusal == "plus_required" }
            let keeper = Keeper()
            keeper.refuses = "plus_required"
            #expect(SendSetupView.refusal(sender.refusal, .addDevice, keeping: keeper) != nil)
            #expect(SendSetupView.refusal(sender.refusal, .move, keeping: keeper) == nil)
            #expect(SendSetupView.refusal("other", .addDevice, keeping: keeper) == nil)
            #expect(SendSetupView.refusal(sender.refusal, .addDevice, keeping: nil) == nil)
        }
        try await step("a Mac shows a code to send with and never scans, and the phone scans it and receives") {
            #expect(SendSetupView.way(for: .mac) == .showCode && SendSetupView.way(for: .phone) == .scan)
            let fake = FakeSetup()
            let sender = try await sender(fake)
            await sender.showCode()
            guard case .showing(let code, let expires) = sender.state else {
                Issue.record("no code: \(sender.state)")
                return
            }
            #expect(code == FakeSetup.shownSendingCode && expires == Self.shown.addingTimeInterval(300))
            fake.arrive()
            try await waitUntil("sent") { sender.state == .sent(device: "New phone") }

            for (failure, shown) in [("timedOut", SendSetupModel.Failure.expired), ("noNeighbours", .cannotListen)] {
                let late = FakeSetup()
                let showing = try await self.sender(late)
                await showing.showCode()
                late.fail(failure)
                try await waitUntil("failed \(failure)") { showing.state == .failed(shown) }
            }
            let expired = FakeSetup()
            let again = try await self.sender(expired)
            await again.showCode()
            expired.fail("timedOut")
            try await waitUntil("expired") { again.state == .failed(.expired) }
            expired.change { $0.failure = nil }
            again.scanAgain()
            #expect(again.state == .scanning)
            await again.showCode()
            guard case .showing = again.state else {
                Issue.record("no new code: \(again.state)")
                return
            }
            again.cancel()

            let phone = FakeSetup()
            phone.arrive()
            let receiver = try await receiver(phone)
            await receiver.scan(FakeSetup.shownSendingCode)
            guard case .choosing(let preview) = receiver.state else {
                Issue.record("not choosing: \(receiver.state)")
                return
            }
            #expect(preview.items == FakeSetup.twoAccounts)
            #expect(await phone.engine.commands.contains(CommandRequest(command: "setup.pair", params: ["code": FakeSetup.shownSendingCode])))
            await receiver.restoreChosen()
            #expect(receiver.state == .restoring)
            await receiver.scan(FakeSetup.shownSendingCode)
            try await inReport(receiver)
            #expect(await phone.engine.commands.filter { $0.command == "setup.pair" && $0.params["code"] != nil }.count == 1)
        }
        try await step("a device with a camera opens on the scanner and a Mac on its code, a scanned code that is not a sender's is told apart, and scanning ends the own listener without the scanner changing") {
            let camera = FakeSetup()
            let phone = try await receiver(camera)
            await phone.open(canScan: true)
            #expect(phone.state == .scanningCode)
            #expect(await camera.engine.commands.filter { $0.command == "setup.pair" }.isEmpty)
            await phone.start()
            guard case .showing = phone.state else {
                Issue.record("no code shown instead: \(phone.state)")
                return
            }
            phone.cancel()
            let mac = try await receiver(FakeSetup())
            await mac.open(canScan: false)
            guard case .showing = mac.state else {
                Issue.record("the Mac shows no code: \(mac.state)")
                return
            }
            mac.cancel()
            for (code, failure) in [
                ("not a code", ReceiveSetupModel.Failure.notACode), (FakeSetup.receivingCode, .receivesToo), (FakeSetup.newerCode, .newerCode)
            ] {
                let receiver = try await receiver(FakeSetup())
                await receiver.scan(code)
                #expect(receiver.state == .failed(failure))
            }
            let fake = FakeSetup()
            let receiver = try await receiver(fake)
            receiver.beginScanning()
            #expect(receiver.state == .starting, "scanning begins only from a shown code")
            await receiver.start()
            receiver.beginScanning()
            #expect(receiver.state == .scanningCode)
            try await waitUntil("the own listener ended") { fake.state.cancelled == 1 }
            fake.fail("timedOut")
            let ended = try #require(receiver.stoppedMove)
            try await finished(ended, "the own code's move ends").get()
            #expect(receiver.state == .scanningCode)
            await receiver.scan("not a code")
            #expect(receiver.state == .failed(.notACode))
            // The owner came from scanning, so the way on is the scanner again.
            #expect(receiver.failedScanning)
            receiver.scanAgain()
            #expect(receiver.state == .scanningCode)
            await receiver.scan("not a code")
            #expect(receiver.state == .failed(.notACode))
            await receiver.start()
            guard case .showing = receiver.state else {
                Issue.record("not showing: \(receiver.state)")
                return
            }
            for failure in ["timedOut", "connectionLost"] {
                let nothing = FakeSetup()
                nothing.fail(failure)
                let scanner = try await self.receiver(nothing)
                await scanner.scan(FakeSetup.shownSendingCode)
                try await waitUntil("not found") { scanner.state == .failed(.notFound) }
            }
            let handshake = FakeSetup()
            handshake.fail("handshakeFailed")
            let scanner = try await self.receiver(handshake)
            await scanner.scan(FakeSetup.shownSendingCode)
            try await waitUntil("handshake") { scanner.state == .failed(.handshake) }
            let lostAfter = FakeSetup()
            lostAfter.arrive()
            lostAfter.change { $0.failAfterConnecting = "connectionLost" }
            let connected = try await self.receiver(lostAfter)
            await connected.scan(FakeSetup.shownSendingCode)
            try await waitUntil("lost") { connected.state == .failed(.lost) }
            // The vault's signature declined while joining goes back where the owner began: the
            // scanner after a scanned code, a new code after one shown.
            for scanned in [true, false] {
                let declining = FakeSetup()
                declining.arrive()
                declining.change { $0.presenceAfterUse = true }
                let joining = ReceiveSetupModel(
                    setup: try await model(declining), now: { Self.shown }, others: { _ in EngineAnswer(text: "cancel") })
                if scanned {
                    await joining.scan(FakeSetup.shownSendingCode)
                    try await waitUntil("back to the scanner") { joining.state == .scanningCode }
                } else {
                    await joining.start()
                    try await waitUntilAsync("a new code") {
                        await declining.engine.commands.filter { $0.command == "setup.pair" }.count == 2
                    }
                    try await waitUntil("it shows") { if case .showing = joining.state { true } else { false } }
                }
            }
            let started = FakeSetup()
            let late = try await self.receiver(started)
            await late.scan("not a code")
            await late.start()
            started.fail("timedOut")
            try await waitUntil("expired") { late.state == .failed(.expired) }
            // A code this device showed is not scanning: its way on is a new code.
            #expect(!late.failedScanning)
            late.scanAgain()
            #expect(late.state == .failed(.expired))
        }
        try await step("only one photo of a code is in flight, and one that did not come can be tried again") {
            var shutter = PhotoShutter()
            let first = shutter.press()
            let second = shutter.press()
            let outcome = shutter.finished(photo: true)
            let third = shutter.press()
            #expect(first && !second && third && outcome == .deliver)
            var failing = PhotoShutter()
            let pressed = failing.press()
            let outcome2 = failing.finished(photo: false)
            #expect(pressed && outcome2 == .fail && failing.phase == .failed)
            let retry = failing.press()
            #expect(retry)
        }
        try await step("the sending side shows a code typed on the receiving side, a wrong one ends it, an approval shows its code, the vault's account is fixed and said when it did not come, and a device brought in says so; the receiver knows whether it is added or the setup moved") {
            let page = try #require(URL(string: "https://auth.example.org/device?user_code=WDJB"))
            let approval = (page: page.absoluteString, userCode: "WDJB", account: "pat@example.org")
            let fake = FakeSetup()
            fake.change {
                $0.confirmationCode = "482913"
                $0.holdAfterCode = true
                $0.approve = approval
            }
            fake.arrive()
            let outcomes = PairingOutcomes()
            let sender = SendSetupModel(
                client: try await fake.client(), unlock: FakeUnlock(answer: true), addsDevice: { true }, now: { Self.shown },
                paired: { outcomes.sent.append($0) })
            await sender.scanned(FakeSetup.receivingCode)
            try await waitUntil("the code") { sender.state == .confirmationCode("482913") }
            fake.change { $0.holdAfterCode = false }
            try await waitUntil("approving") {
                sender.state == .approving(account: "pat@example.org", page: page, userCode: "WDJB")
            }
            fake.change { $0.approve = nil }
            try await waitUntil("sent") { sender.state == .sent(device: "New phone") }

            let wrong = FakeSetup()
            wrong.change {
                $0.confirmationCode = "111111"
                $0.failAfterConfirm = "wrongCode"
            }
            wrong.arrive()
            let wrongSender = SendSetupModel(
                client: try await wrong.client(), unlock: FakeUnlock(answer: true), addsDevice: { true }, now: { Self.shown },
                paired: { outcomes.sent.append($0) })
            await wrongSender.scanned(FakeSetup.receivingCode)
            try await waitUntil("the wrong code") { wrongSender.state == .failed(.wrongCode) }
            #expect(outcomes.sent == [.listed, .stopped])
            let older = try await self.sender(FakeSetup())
            await older.scanned(FakeSetup.olderCode)
            #expect(older.state == .wrongCode(.olderVersion))

            let pairing = FakeSetup()
            pairing.change {
                $0.confirmationCode = "482913"
                $0.fixed = ["pat@example.org"]
                $0.approve = approval
                $0.failToRestore = ["pat@example.org"]
            }
            let receiver = ReceiveSetupModel(
                setup: try await model(pairing), now: { Self.shown }, arrived: { true },
                paired: { outcomes.received.append($0) })
            await receiver.start()
            pairing.arrive()
            try await waitUntil("typing the code") { receiver.state == .typingCode }
            receiver.typed(" 482913 ")
            try await waitUntil("choosing") { if case .choosing = receiver.state { true } else { false } }
            #expect(receiver.setup.isFixed("pat@example.org"))
            receiver.setup.setIncluded("pat@example.org", false)
            #expect(receiver.setup.isIncluded("pat@example.org"))
            await receiver.restoreChosen()
            try await waitUntil("approving") { receiver.state == .approving }
            pairing.change { $0.approve = nil }
            try await inReport(receiver)
            #expect(receiver.keptAccountMissing)
            #expect(!receiver.joined)
            try await waitUntil("told") { !outcomes.received.isEmpty }
            #expect(outcomes.received == [UsagePairing(side: .received, outcome: .notListed, kept: true)])
            #expect(Array(pairing.state.answers.prefix(2)) == [EngineAnswer(text: "482913"), EngineAnswer(text: "use")])

            let typo = FakeSetup()
            typo.change { $0.confirmationCode = "482913" }
            let mistyped = try await self.receiver(typo)
            await mistyped.start()
            typo.arrive()
            try await waitUntil("typing the code") { mistyped.state == .typingCode }
            mistyped.typed("000000")
            try await waitUntil("the wrong code") { mistyped.state == .failed(.wrongCode) }

            let member = FakeSetup()
            member.change { $0.fixed = ["pat@example.org"] }
            let joining = ReceiveSetupModel(setup: try await model(member), now: { Self.shown }, arrived: { true })
            try await choosing(joining, member)
            #expect(joining.addsDevice)
            await joining.restoreChosen()
            try await waitUntil("in sync with the other devices") { joining.joined }
            // A plain move adds this device to nothing, whatever the build keeps.
            let moved = FakeSetup()
            let brought = ReceiveSetupModel(setup: try await model(moved), now: { Self.shown }, arrived: { true })
            try await choosing(brought, moved)
            #expect(!brought.addsDevice)
            await brought.restoreChosen()
            try await inReport(brought)
            #expect(!brought.joined && !brought.addsDevice)
        }
        try await step("Settings offers back up and move without a keeper; with one, that is the only way: no backup file and no plain move, and only adding a device asks the keeper first") {
            #expect(SetupSection.form(keeping: nil) == .backUpAndMove)
            #expect(SetupSection.offersFiles(keeping: nil))
            let keeper = Keeper()
            #expect(SetupSection.form(keeping: keeper) == .none)
            #expect(!SetupSection.offersFiles(keeping: keeper))
            // A file opened from elsewhere brings nothing where the keeper is the way.
            let app = AppModel()
            app.modules.setupKeeping = keeper
            app.setup.openSetupFile(URL(fileURLWithPath: "/nowhere/setup.outwright-setup"))
            #expect(app.setup.setupFileToOpen == nil)
            keeper.keepsSetup = true
            // Moving (Back up and move) goes straight to the move; adding a device (the vault's pages) asks
            // the keeper first, where the owner may have the vault. Sending adds the device only while the
            // vault is on here.
            #expect(SendSetupView.gate(.move, keeping: keeper) == nil)
            #expect(SendSetupView.gate(.addDevice, keeping: keeper) != nil)
            #expect(SendSetupView.gate(.addDevice, keeping: nil) == nil)
            #expect(SendSetupView.adds(keeping: keeper))
            keeper.keepsSetup = false
            #expect(!SendSetupView.adds(keeping: keeper) && !SendSetupView.adds(keeping: nil))
            keeper.available = false
            #expect(SendSetupView.gate(.addDevice, keeping: keeper) == nil)
        }
    }
}
