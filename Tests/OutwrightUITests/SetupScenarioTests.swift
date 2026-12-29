// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import LocalAuthentication
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import SwiftUI
import Testing

@testable import OutwrightUI

private let typed = FakeSetup.passphrase.replacingOccurrences(of: "-", with: " ").uppercased()
/// A passphrase of the owner's own, as an export is given it.
private let own = "my sister bakes bread every sunday in Lund"
private let pat = SetupItem(kind: .account, label: "pat@example.org")
private let lee = SetupItem(kind: .account, label: "lee@example.org")
private let secretDifference = FakeSetup.Difference(kind: "accountSecret", account: "pat@example.org", id: "secret:pat")
private let signatureDifference = FakeSetup.Difference(kind: "signature", account: "lee@example.org", id: "signature:lee")

private func setupFile(_ fake: FakeSetup) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("setup.outwright-setup")
    try fake.state.file.write(to: url)
    return url
}

private func removeFile(_ file: URL) { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

/// Moving to a new device by the setup file (export, passphrase, preview, what differs, the report),
/// the first run waiting for a file, and what the restore leaves to the app (notifications, the phone's
/// contacts). The move over the network is `SetupNetworkScenarioTests`'.
@MainActor @Suite struct SetupScenarioTests {
    private func model(
        _ fake: FakeSetup, unlocks: Bool = true, notices: SetupNotices = .none,
        phoneContacts: SetupPhoneContacts = .none
    ) async throws -> SetupModel {
        SetupModel(
            client: try await fake.client(), unlock: FakeUnlock(answer: unlocks), notices: notices,
            phoneContacts: phoneContacts)
    }

    private func opened(_ model: SetupModel, _ file: URL) async {
        await model.open(file)
        await model.enter(typed)
    }

    @Test(.scenario) func movingBySetupFile() async throws {
        let fake = FakeSetup()
        let file = try setupFile(fake)
        defer { removeFile(file) }

        try await step("what goes in is shown before unlocking, and an export needs the unlock") {
            let locked = try await model(fake, unlocks: false)
            await locked.loadItems()
            #expect(locked.items == FakeSetup.twoAccounts)
            #expect(await locked.export(purpose: .backup, passphrase: own) == .cancelled)
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: locked.exportFolder.path)) ?? []).isEmpty)
            let failing = SetupModel(client: try await fake.client(), unlock: FakeUnlock(outcome: .failed))
            #expect(await failing.export(purpose: .backup, passphrase: own) == .failed)
            #expect(await !fake.engine.commands.contains { $0.command == "setup.export" })
            // The passphrase is the owner's own: without one nothing is unlocked or made.
            let unchosen = try await model(fake)
            #expect(await unchosen.export(purpose: .backup, passphrase: "") == .weakPassphrase)
            #expect(await !fake.engine.commands.contains { $0.command == "setup.export" })
            #expect(SystemDeviceUnlock.outcome(of: LAError(.userCancel)) == .refused)
            #expect(SystemDeviceUnlock.outcome(of: LAError(.authenticationFailed)) == .refused)
            #expect(SystemDeviceUnlock.outcome(of: LAError(.notInteractive)) == .failed)
            #expect(SystemDeviceUnlock.outcome(of: CocoaError(.fileReadUnknown)) == .failed)
        }
        try await step("an export is a temporary file sealed with the owner's own passphrase that goes when the sheet does") {
            let move = try await model(fake)
            guard case .file(let url) = await move.export(purpose: .move, passphrase: own) else {
                Issue.record("no file")
                return
            }
            #expect(url.standardizedFileURL.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path))
            #expect(try Data(contentsOf: url) == fake.state.file)
            #expect(move.exported == FakeSetup.twoAccounts && fake.state.exports.last?["passphrase"] == own)
            move.dismissed()
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
        try await step("a weak passphrase makes no file, and a file that cannot be made is told apart") {
            let weak = try await model(fake)
            // As it is typed, the screen is told how far the passphrase has got, and when it is enough.
            let short = try #require(await weak.strength(of: "hunter2"))
            #expect(!short.enough && short.share < 100)
            #expect(await weak.strength(of: own)?.enough == true)
            #expect(await weak.export(purpose: .backup, passphrase: "hunter2") == .weakPassphrase)
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: weak.exportFolder.path)) ?? []).isEmpty)
            for (failure, shown) in [("tooLarge", ExportState.cannotBeMade), ("malformed", .cannotBeMade), ("", .failed)] {
                fake.change { $0.exportFailure = failure }
                let failing = try await model(fake)
                #expect(await failing.export(purpose: .backup, passphrase: own) == shown, "\(failure)")
                failing.dismissed()
            }
            fake.change { $0.exportFailure = nil }
        }
        try await step("a file that cannot be read says so, however it fails, and one is read off the main actor") {
            let missing = try await model(fake)
            await missing.open(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            #expect(missing.state == .unreadable)
            let large = try setupFile(fake)
            defer { removeFile(large) }
            try Data(count: EngineClient.setupFileLimit + 1).write(to: large)
            let tooLarge = try await model(fake)
            await tooLarge.open(large)
            #expect(tooLarge.state == .unreadable)
            let slow = try SlowFile(Data("not a setup file".utf8))
            defer { slow.remove() }
            let feeding = Task { try await slow.feed() }
            let reading = try await model(fake)
            await reading.open(slow.url)
            try await finished(feeding).get()
            #expect(slow.fedByMain, "the main actor ran while the file was read")
            #expect(reading.state == .entry(problem: nil))
            reading.dismissed()
        }
        try await step("a wrong passphrase lets the owner try again with the same file, and the owner's own opens it") {
            let model = try await model(fake)
            await model.open(file)
            #expect(model.state == .entry(problem: nil))
            await model.enter("   ")
            #expect(model.state == .entry(problem: .notTheWords))
            await model.enter("one two three four five six")
            #expect(model.state == .entry(problem: .wrongPassphrase))
            await model.enter(typed)
            guard case .preview(let preview) = model.state else {
                Issue.record("no preview: \(model.state)")
                return
            }
            #expect(preview.items == FakeSetup.twoAccounts && preview.device == "Old phone")
            #expect(preview.created == Date(timeIntervalSince1970: 1_795_168_800))
            #expect(fake.state.imports.count == 3)
            #expect(fake.state.imports.allSatisfy { $0["data"] == fake.state.file.base64EncodedString() })
            model.dismissed()
            fake.change { $0.passphrase = "my dog Bruno chases cars" }
            let own = try await self.model(fake)
            await own.open(file)
            await own.enter("my dog Bruno chases cars")
            guard case .preview = own.state else {
                Issue.record("no preview: \(own.state)")
                return
            }
            own.dismissed()
            fake.change { $0.passphrase = FakeSetup.passphrase }
            let words = try await self.model(fake)
            let completions = await words.suggestions(for: "abacus abd")
            #expect(!completions.isEmpty && completions.allSatisfy { $0.hasPrefix("abd") })
            #expect(await words.suggestions(for: "abacus ").isEmpty)
            #expect(await words.suggestions(for: "abacus").isEmpty)
        }
        try await step("a restore with nothing different reports at once, and one with nothing to list too") {
            fake.change { $0.asked = []; $0.answers = [] }
            let plain = try await model(fake)
            await opened(plain, file)
            #expect(plain.isIncluded("pat@example.org"))
            await plain.restore()
            #expect(plain.question == nil && plain.state == .report(SetupReport(added: FakeSetup.twoAccounts)))
            #expect(fake.state.asked == ["list"])
            fake.change { $0.items = [] }
            let empty = try await model(fake)
            await opened(empty, file)
            #expect(empty.state == .report(SetupReport()))
            fake.change { $0.items = FakeSetup.twoAccounts }
        }
        try await step("what differs is asked one at a time after the button, and an account switched off is left off") {
            fake.change {
                $0.asked = []
                $0.answers = []
                $0.differences = [secretDifference, signatureDifference]
            }
            let model = try await model(fake)
            await opened(model, file)
            #expect(model.question == nil)
            model.setIncluded("Pat@example.org", false)
            let restoring = Task { await model.restore() }
            try await waitUntil("the signature question") { model.question?.differenceID == "signature:lee" }
            #expect(model.question?.account == "lee@example.org" && model.question?.use.english == "Use it")
            model.answer(useOther: true)
            #expect(model.question == nil, "answering clears the question at once")
            try await finished(restoring).get()
            #expect(fake.state.asked == ["list", "signature"])
            #expect(fake.state.answers == [EngineAnswer(text: "use", leaveOff: ["pat@example.org"]), EngineAnswer(text: "use")])
            model.setIncluded("pat@example.org", true)
            #expect(!model.isIncluded("pat@example.org"), "after the restore the choice is fixed")
            guard case .report(let report) = model.state else {
                Issue.record("no report: \(model.state)")
                return
            }
            #expect(report.replaced == [lee] && report.skipped == [SetupSkip(item: pat, reason: .leftOff)])
        }
        try await step("closing the sheet while asked stops the import, and a new preview forgets an unfinished question") {
            fake.change { $0.answers = []; $0.differences = [secretDifference] }
            let model = try await model(fake)
            await opened(model, file)
            let restoring = Task { await model.restore() }
            try await waitUntil("a question") { model.question != nil }
            await model.open(file)
            try await finished(restoring).get()
            #expect(model.question == nil && model.state == .entry(problem: nil))
            try await waitUntil("the import cancelled") { fake.state.answers.last == EngineAnswer(text: "cancel") }
            fake.change { $0.answers = [] }
            await model.enter(typed)
            let again = Task { await model.restore() }
            try await waitUntil("a question") { model.question != nil }
            model.dismissed()
            try await finished(again).get()
            try await waitUntil("the import cancelled") { fake.state.answers.last == EngineAnswer(text: "cancel") }
            fake.change { $0.differences = [] }
        }
        try await step("the accounts left off before are off again, and a damaged file is unreadable") {
            fake.change { $0.leftOff = ["lee@example.org"] }
            let model = try await model(fake)
            await opened(model, file)
            #expect(!model.isIncluded("LEE@example.org") && model.isIncluded("pat@example.org"))
            model.dismissed()
            fake.change { $0.leftOff = [] }
            let original = fake.state.file
            fake.change { $0.file = Data("another file".utf8) }
            let damaged = try await self.model(fake)
            await opened(damaged, file)
            #expect(damaged.state == .unreadable)
            fake.change { $0.file = original }
        }
        try await step("restored accounts that notify set push up and ask for permission once, others nothing") {
            let pushed = SetupAsked()
            let asked = SetupAsked()
            let notify = try await model(fake, notices: SetupNotices(anyOn: { true }, ask: { asked.ask() }, pushUp: { _ = pushed.ask() }))
            await opened(notify, file)
            await notify.restore()
            #expect(pushed.times == 1 && asked.times == 1)
            let quiet = SetupAsked()
            let silent = try await model(fake, notices: SetupNotices(anyOn: { false }, ask: { quiet.ask() }, pushUp: { _ = quiet.ask() }))
            await opened(silent, file)
            await silent.restore()
            #expect(quiet.times == 0)
        }
        try await step("restored accounts that save to the phone ask for access, and what could not be turned off is not reported off") {
            func restored(_ contacts: SetupPhoneContactsDouble, saving: [String]) async throws -> SetupModel {
                fake.change { $0.savesContactsToPhone = saving }
                let model = try await self.model(fake, phoneContacts: contacts.setup)
                await opened(model, file)
                await model.restore()
                return model
            }
            let refused = SetupPhoneContactsDouble(allows: false)
            let off = try await restored(refused, saving: ["pat@example.org"])
            #expect(refused.saved == [pat] && refused.asked == 1 && refused.off == [pat])
            #expect(off.state == .report(SetupReport(added: FakeSetup.twoAccounts, phoneContactsOff: [pat], savesContactsToPhone: [pat])))
            let allowed = SetupPhoneContactsDouble(allows: true)
            let kept = try await restored(allowed, saving: ["pat@example.org"])
            #expect(allowed.asked == 1 && allowed.off.isEmpty)
            #expect(kept.state == .report(SetupReport(added: FakeSetup.twoAccounts, savesContactsToPhone: [pat])))
            let stuck = try await restored(SetupPhoneContactsDouble(allows: false, stuck: ["pat@example.org"]), saving: ["pat@example.org"])
            #expect(stuck.state == .report(SetupReport(added: FakeSetup.twoAccounts, savesContactsToPhone: [pat])))
            let none = SetupPhoneContactsDouble(allows: false)
            _ = try await restored(none, saving: [])
            #expect(none.asked == 0 && none.off.isEmpty)
        }
        try await step("the app's setup renews push for accounts that notify") {
            let renewing = FakeSetup()
            let renewed = try setupFile(renewing)
            defer { removeFile(renewed) }
            await renewing.answerCommands()
            let switchOn: [String: JSONValue] = [
                "key": .string("notifications.pat"), "title": .string("Notifications"), "group": .string("Accounts"),
                "account": .string("pat"), "control": .string("toggle"), "choices": .array([]), "value": .bool(true)
            ]
            await renewing.engine.setSettingsAnswer(.object(["snapshot": .object(["fields": .array([.object(switchOn)])])]))
            let app = AppModel(client: AppModel.engineClient(renewing.engine), host: FakeEngineHost())
            app.push.notifyPermission = { true }
            await app.startEngine()
            let model = try #require(app.setup.setupModel())
            await opened(model, renewed)
            await model.restore()
            try await waitUntil("push renewed") { renewing.state.pushRenewals > 0 }
        }
    }

    @Test(.scenario) func aSetupFileOpenedAtLaunchAndWhatTheRestoreLeavesToTheApp() async throws {
        let absent = FileManager.default.temporaryDirectory.appendingPathComponent("absent.outwright-setup")
        func inbox(_ name: String, _ fake: FakeSetup = FakeSetup()) throws -> (inbox: URL, file: URL) {
            let made = try setupFile(fake)
            let inbox = made.deletingLastPathComponent()
            let file = inbox.appendingPathComponent(name)
            try FileManager.default.moveItem(at: made, to: file)
            return (inbox, file)
        }

        try await step("a file opened at the first launch holds the first-run screen back until the restore closes") {
            let app = AppModel()
            app.setup.openSetupFile(absent)
            app.appeared()
            #expect(!app.isAddingAccount && app.setup.setupFileToOpen != nil)
            app.setup.setupFileToOpen = nil
            app.setup.setupFileClosed()
            #expect(app.isAddingAccount)
        }
        try await step("a file waits for a sheet or the first run's own restore, and a newer file replaces a pending one") {
            let app = AppModel()
            app.isShowingHelp = true
            app.setup.openSetupFile(absent)
            app.appeared()
            #expect(!app.isAddingAccount)
            app.isShowingHelp = false
            app.openPending()
            #expect(app.setup.setupFileToOpen != nil)

            let bringing = AppModel()
            bringing.setup.isBringingSetup = true
            bringing.setup.openSetupFile(absent)
            #expect(bringing.setup.setupFileToOpen == nil)
            bringing.setup.isBringingSetup = false
            bringing.openPending()
            #expect(bringing.setup.setupFileToOpen != nil)

            let first = AppModel()
            first.isAddingAccount = true
            first.setup.firstRunHeld = true
            first.setup.openSetupFile(absent)
            #expect(first.isAddingAccount && first.setup.setupFileToOpen == nil)
            first.setup.firstRunHeld = false
            #expect(!first.isAddingAccount)
            first.openPending()
            #expect(first.setup.setupFileToOpen != nil)

            let newer = AppModel()
            let older = FileManager.default.temporaryDirectory.appendingPathComponent("older.outwright-setup")
            newer.isShowingHelp = true
            newer.setup.openSetupFile(older)
            newer.isShowingHelp = false
            newer.setup.openSetupFile(absent)
            #expect(newer.setup.setupFileToOpen?.url == absent)
            newer.setup.setupFileToOpen = nil
            newer.openPending()
            #expect(newer.setup.setupFileToOpen == nil)
        }
        try await step("a file handed over at a cold launch survives the launch cleanup and restores, and stale ones are swept") {
            let fake = FakeSetup()
            let (folder, file) = try inbox("opened.outwright-setup", fake)
            defer { try? FileManager.default.removeItem(at: folder) }
            LaunchCleanup.removeEntries(of: [SetupModel.temporaryFolder], before: Date())
            let app = AppModel()
            app.setup.openSetupFile(file)
            app.appeared()
            #expect(FileManager.default.fileExists(atPath: file.path))
            let model = SetupModel(client: try await fake.client(), unlock: FakeUnlock(answer: true))
            await model.open(try #require(app.setup.setupFileToOpen).url)
            await model.enter(typed)
            await model.restore()
            #expect(model.state == .report(SetupReport(added: FakeSetup.twoAccounts)))

            let (stale, waiting) = try inbox("waiting.outwright-setup")
            defer { try? FileManager.default.removeItem(at: stale) }
            let old = stale.appendingPathComponent("stale.outwright-setup")
            let other = stale.appendingPathComponent("other.pdf")
            try Data([1]).write(to: old)
            try Data([2]).write(to: other)
            let waitingApp = AppModel()
            waitingApp.isShowingHelp = true
            waitingApp.setup.openSetupFile(waiting)
            waitingApp.setup.setupFileClosed(inbox: stale)
            #expect(!FileManager.default.fileExists(atPath: old.path))
            #expect(FileManager.default.fileExists(atPath: waiting.path) && FileManager.default.fileExists(atPath: other.path))
            try Data([1]).write(to: old)
            let showing = AppModel()
            showing.setup.openSetupFile(waiting)
            showing.setup.sweepSetupFiles(inbox: stale)
            #expect(!FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: waiting.path))
        }
        try await step("a restored account keeps saving to the phone through the app, and refused access is the answer") {
            let phone = FakePhone()
            let export = PhoneExport(phone: phone)
            let world = try await MailWorld.make(phone: export)
            defer { world.close() }
            let key = SetupItem(kind: .contactKey, label: "cy@example.org")
            let contacts = world.app.setup.phoneContactsForSetup()
            #expect(await contacts.saving([pat, key, lee]) == [pat, lee])
            #expect(export.saves("pat@example.org") && export.saves("lee@example.org") && !export.saves("cy@example.org"))
            #expect(await contacts.ask())
            #expect(await contacts.turnOff([lee]) == [lee])
            #expect(export.saves("pat@example.org") && !export.saves("lee@example.org"))
            let refused = try await MailWorld.make(phone: PhoneExport(phone: FakePhone(grants: false)))
            defer { refused.close() }
            #expect(await !refused.app.setup.phoneContactsForSetup().ask())
            let without = try await MailWorld.make()
            defer { without.close() }
            let none = without.app.setup.phoneContactsForSetup()
            #expect(await none.saving([pat]).isEmpty)
            #expect(await none.ask() == false)
            #expect(await none.turnOff([pat]).isEmpty)
        }
        try await step("a copied code is cleared when it expires unless something else was copied since or the clipboard expires by itself") {
            let expiry = Date(timeIntervalSince1970: 1_000)
            let board = MemoryClipboard(expiresByItself: false)
            let clipboard = SetupClipboard(board: board)
            _ = clipboard.copy("code-1", until: expiry)
            #expect(board.text() == "code-1" && SetupClipboard(board: board).pasted() == "code-1")
            let second = clipboard.copy("code-2", until: expiry)
            clipboard.expire(second)
            #expect(board.text() == nil)
            let other = clipboard.copy("code-3", until: expiry)
            board.copiedElsewhere("the owner's")
            clipboard.expire(other)
            #expect(board.text() == "the owner's")
            let own = MemoryClipboard(expiresByItself: true)
            let copy = SetupClipboard(board: own).copy("code-4", until: expiry)
            let before = own.changeCount
            SetupClipboard(board: own).expire(copy)
            #expect(own.changeCount == before)
            SetupClipboard(board: board).copyExpiring("code-5", until: Date.now.addingTimeInterval(600))
            SetupClipboard.expireOutstanding()
            #expect(board.text() == nil)
        }
        try await step("the rows of a report count the keys and skips, and a text shown is one clean line") {
            let items = [pat, SetupItem(kind: .contactKey, label: "kim (1)"), SetupItem(kind: .contactKey, label: "lee (2)"),
                         SetupItem(kind: .addressSettings, label: "pat@example.org")]
            #expect(SetupRow.rows(items) == [.item(pat), .counted(.contactKey, 2), .item(items[3])])
            let skips = [
                SetupSkip(item: pat, reason: .failed), SetupSkip(item: items[1], reason: .alreadyHere),
                SetupSkip(item: items[2], reason: .failed), SetupSkip(item: SetupItem(kind: .contactKey, label: "max (3)"), reason: .alreadyHere)
            ]
            #expect(SetupRow.skipRows(skips) == [
                SetupSkipRow(row: .item(pat), reason: .failed), SetupSkipRow(row: .counted(.contactKey, 2), reason: .alreadyHere),
                SetupSkipRow(row: .counted(.contactKey, 1), reason: .failed)
            ])
            #expect(!SetupRow.partName("").isEmpty && SetupRow.partName("Future things") == "Future things")
            #expect(SetupTextCleaning.line("Use it\u{202E} here\nnow") == "Use it here now")
            #expect(SetupTextCleaning.line(String(repeating: "a", count: 2000)).count == SetupTextCleaning.longest)
        }
    }
}

@MainActor
private final class MemoryClipboard: TextClipboard {
    let expiresByItself: Bool
    private(set) var changeCount = 0
    private(set) var contents: String?

    init(expiresByItself: Bool) { self.expiresByItself = expiresByItself }

    func setText(_ text: String, expires: Date) {
        changeCount += 1
        contents = text
    }

    func text() -> String? { contents }

    func clearContents() {
        changeCount += 1
        contents = nil
    }

    func copiedElsewhere(_ text: String) {
        changeCount += 1
        contents = text
    }
}
