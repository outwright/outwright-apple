// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import LocalAuthentication
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightUI

@MainActor @Suite struct SetupModelTests {
    /// Counts the times the owner was asked to allow notifications.
    final class Asked: Sendable {
        private let count = Mutex(0)
        var times: Int { count.withLock { $0 } }
        func ask() -> Bool {
            count.withLock { $0 += 1 }
            return true
        }
    }

    static func model(
        _ fake: FakeSetup, unlocks: Bool = true, notices: SetupNotices = .none,
        phoneContacts: SetupPhoneContacts = .none
    ) async throws -> SetupModel {
        SetupModel(
            client: try await fake.client(), unlock: FakeUnlock(answer: unlocks), notices: notices,
            phoneContacts: phoneContacts)
    }

    /// A setup file in a folder of its own, holding what the fake engine opens.
    static func file(_ fake: FakeSetup = FakeSetup()) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("setup.outwright-setup")
        try fake.state.file.write(to: url)
        return url
    }

    /// Removes a fixture's folder.
    static func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    /// The passphrase as the owner types it: spaces, any case.
    static let typed = FakeSetup.passphrase.replacingOccurrences(of: "-", with: " ").uppercased()

    @Test func whatGoesInIsShownBeforeUnlocking() async throws {
        let model = try await Self.model(FakeSetup(), unlocks: false)
        await model.loadItems()
        #expect(model.items == FakeSetup.twoAccounts)
    }

    @Test func exportNeedsUnlock() async throws {
        let fake = FakeSetup()
        let model = try await Self.model(fake, unlocks: false)
        #expect(await model.export(purpose: .backup) == .cancelled)
        let written = (try? FileManager.default.contentsOfDirectory(atPath: model.exportFolder.path)) ?? []
        #expect(written.isEmpty)
        #expect(await !fake.engine.commands.contains { $0.command == "setup.export" })
    }

    @Test func anUnlockThatFailsIsAFailureNotACancel() async throws {
        let fake = FakeSetup()
        let model = SetupModel(client: try await fake.client(), unlock: FakeUnlock(outcome: .failed))
        #expect(await model.export(purpose: .backup) == .failed)
        #expect(await !fake.engine.commands.contains { $0.command == "setup.export" })
    }

    @Test func theDeviceLockTellsTheOwnerCancellingFromAFailure() {
        #expect(SystemDeviceUnlock.outcome(of: LAError(.userCancel)) == .refused)
        #expect(SystemDeviceUnlock.outcome(of: LAError(.systemCancel)) == .refused)
        #expect(SystemDeviceUnlock.outcome(of: LAError(.authenticationFailed)) == .refused)
        #expect(SystemDeviceUnlock.outcome(of: LAError(.notInteractive)) == .failed)
        #expect(SystemDeviceUnlock.outcome(of: LAError(.invalidContext)) == .failed)
        #expect(SystemDeviceUnlock.outcome(of: CocoaError(.fileReadUnknown)) == .failed)
    }

    @Test func exportWritesTheFileToATemporaryPlace() async throws {
        let fake = FakeSetup()
        let model = try await Self.model(fake)
        guard case .file(let url, let passphrase) = await model.export(purpose: .move) else {
            Issue.record("no file")
            return
        }
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.path
        #expect(url.standardizedFileURL.path.hasPrefix(temporary))
        #expect(try Data(contentsOf: url) == fake.state.file)
        #expect(passphrase.words.count == 6)
        #expect(passphrase.display == FakeSetup.passphrase)
        #expect(model.exported == FakeSetup.twoAccounts)

        model.dismissed()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// A passphrase the owner chose goes to the engine as typed, which makes none of its own; nothing
    /// shows words afterwards.
    @Test func exportWithTheOwnersPassphraseMakesNoWords() async throws {
        let fake = FakeSetup()
        let model = try await Self.model(fake)
        guard case .file(_, let passphrase) = await model.export(purpose: .backup, passphrase: "my dog Bruno chases cars")
        else {
            Issue.record("no file")
            return
        }
        #expect(passphrase.isChosen)
        #expect(fake.state.exports.last?["passphrase"] == "my dog Bruno chases cars")
        model.dismissed()
    }

    @Test func exportWithAPassphraseTooEasyToGuessMakesNoFile() async throws {
        let fake = FakeSetup()
        let model = try await Self.model(fake)
        #expect(await model.export(purpose: .backup, passphrase: "hunter2") == .weakPassphrase)
        let written = (try? FileManager.default.contentsOfDirectory(atPath: model.exportFolder.path)) ?? []
        #expect(written.isEmpty)
        model.dismissed()
    }

    @Test func aFileOpensWithThePassphraseTheOwnerChose() async throws {
        let fake = FakeSetup()
        fake.change { $0.passphrase = "my dog Bruno chases cars" }
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        let model = try await Self.model(fake)
        await model.open(url)
        await model.enter("my dog Bruno chases cars")
        guard case .preview = model.state else {
            Issue.record("no preview: \(model.state)")
            return
        }
        model.dismissed()
    }

    /// A setup file is read away from the main actor: one slow to read (a pipe the main actor
    /// writes only once a reader has it open) leaves the screens free, and shows Opening meanwhile.
    @Test func aSetupFileIsReadOffMain() async throws {
        let fake = FakeSetup()
        let model = try await Self.model(fake)
        let file = try SlowFile(Data("not a setup file".utf8))
        defer { file.remove() }
        let feeding = Task { try await file.feed() }
        await model.open(file.url)
        try await feeding.value
        #expect(file.fedByMain, "the main actor ran while the file was read")
        #expect(model.state == .entry(problem: nil))
        model.dismissed()
    }

    @Test func backupOffersCopyMoveDoesNot() async throws {
        let backup = try await Self.model(FakeSetup())
        _ = await backup.export(purpose: .backup)
        #expect(backup.canCopyPassphrase)
        backup.dismissed()

        let move = try await Self.model(FakeSetup())
        _ = await move.export(purpose: .move)
        #expect(!move.canCopyPassphrase)
        move.dismissed()
    }

    @Test func wrongPassphraseLetsTheOwnerTryAgain() async throws {
        let fake = FakeSetup()
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        let model = try await Self.model(fake)
        await model.open(url)
        #expect(model.state == .entry(problem: nil))

        await model.enter("   ")
        #expect(model.state == .entry(problem: .notTheWords))
        await model.enter("one two three four five six")
        #expect(model.state == .entry(problem: .wrongPassphrase))
        // The file is still there to try again with.
        await model.enter(Self.typed)
        guard case .preview = model.state else {
            Issue.record("no preview: \(model.state)")
            return
        }
        #expect(fake.state.imports.count == 3)
        #expect(fake.state.imports.allSatisfy { $0["data"] == fake.state.file.base64EncodedString() })
        model.dismissed()
    }

    @Test func restoreShowsPreviewThenReport() async throws {
        let fake = FakeSetup()
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        let model = try await Self.model(fake)
        await model.open(url)
        await model.enter(Self.typed)
        guard case .preview(let preview) = model.state else {
            Issue.record("no preview: \(model.state)")
            return
        }
        #expect(preview.items == FakeSetup.twoAccounts)
        #expect(preview.device == "Old phone")
        #expect(preview.created == Date(timeIntervalSince1970: 1_795_168_800))

        await model.restore()
        #expect(model.state == .report(SetupReport(added: FakeSetup.twoAccounts)))
    }

    /// An ordinary import still asks the list and each difference, and what the owner switched off
    /// and answered goes back to the engine.
    @Test func testSetupImportAsksAsToday() async throws {
        let fake = FakeSetup()
        fake.change {
            $0.differences = [
                .init(kind: "servers", account: "pat@example.org", id: "servers:pat"),
                .init(kind: "signature", account: "lee@example.org", id: "signature:lee"),
                .init(kind: "accountSecret", account: "lee@example.org", id: "secret:lee")
            ]
        }
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        let model = try await Self.model(fake)
        await model.open(url)
        await model.enter(Self.typed)
        #expect(model.isIncluded("pat@example.org"))
        model.setIncluded("Pat@example.org", false)

        let restoring = Task { await model.restore() }
        try await waitUntil { model.question?.differenceID == "signature:lee" }
        #expect(model.question?.account == "lee@example.org")
        model.answer(useOther: true)
        try await waitUntil { model.question?.differenceID == "secret:lee" }
        model.answer(useOther: false)
        // A question more than these ends the import, so the test fails rather than waits.
        try await waitUntil {
            if case .report = model.state { return true }
            return model.question != nil
        }
        if model.question != nil { model.dismissed() }
        await restoring.value

        #expect(fake.state.asked == ["list", "signature", "accountSecret"])
        #expect(fake.state.answers == [
            EngineAnswer(text: "use", leaveOff: ["pat@example.org"]), EngineAnswer(text: "use"),
            EngineAnswer(text: "keep")
        ])
        guard case .report(let report) = model.state else {
            Issue.record("no report: \(model.state)")
            return
        }
        #expect(report.added == [SetupItem(kind: .account, label: "lee@example.org")])
        #expect(report.replaced == [SetupItem(kind: .account, label: "lee@example.org")])
        let pat = SetupItem(kind: .account, label: "pat@example.org")
        #expect(report.skipped == [SetupSkip(item: pat, reason: .leftOff)])
    }

    /// The accounts left off the last time show switched off again.
    @Test func theAccountsLeftOffBeforeAreOffAgain() async throws {
        let fake = FakeSetup()
        fake.change { $0.leftOff = ["lee@example.org"] }
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        let model = try await Self.model(fake)
        await model.open(url)
        await model.enter(Self.typed)
        #expect(!model.isIncluded("LEE@example.org"))
        #expect(model.isIncluded("pat@example.org"))
        model.dismissed()
    }

    /// A setup with nothing to list brings what it can here at once, and shows the report.
    @Test func aSetupWithNothingToListReportsAtOnce() async throws {
        let fake = FakeSetup()
        fake.change { $0.items = [] }
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        let model = try await Self.model(fake)
        await model.open(url)
        await model.enter(Self.typed)
        #expect(model.state == .report(SetupReport()))
        #expect(fake.state.asked.isEmpty)
    }

    /// Closing the restore while the list or a question is up tells the engine to stop: nothing is added.
    @Test func dismissingWhileAskedStopsTheImport() async throws {
        let fake = FakeSetup()
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        let model = try await Self.model(fake)
        await model.open(url)
        await model.enter(Self.typed)
        model.dismissed()
        try await waitUntil { fake.state.answers == [EngineAnswer(text: "cancel")] }
    }

    @Test func aFileThatCannotBeReadSaysSo() async throws {
        let model = try await Self.model(FakeSetup())
        await model.open(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        #expect(model.state == .unreadable)
    }

    /// Restored accounts that notify have push set up at once, whatever the owner answers the ask;
    /// accounts that don't leave push alone.
    @Test func restoredAccountsThatNotifySetPushUpAtOnce() async throws {
        let pushed = Asked()
        let fake = FakeSetup()
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        let model = try await Self.model(
            fake, notices: SetupNotices(anyOn: { true }, ask: { false }, pushUp: { _ = pushed.ask() }))
        await model.open(url)
        await model.enter(Self.typed)
        await model.restore()
        #expect(pushed.times == 1)

        let untouched = Asked()
        let silent = try await Self.model(
            FakeSetup(), notices: SetupNotices(anyOn: { false }, ask: { false }, pushUp: { _ = untouched.ask() }))
        await silent.open(url)
        await silent.enter(Self.typed)
        await silent.restore()
        guard case .report = silent.state else {
            Issue.record("no report: \(silent.state)")
            return
        }
        #expect(untouched.times == 0)
    }

    /// The app's own setup screens renew push on the engine once restored accounts that notify came.
    @Test func theAppsSetupRenewsPushForAccountsThatNotify() async throws {
        let fake = FakeSetup()
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        await fake.answerCommands()
        let switchOn: [String: JSONValue] = [
            "key": .string("notifications.pat"), "title": .string("Notifications"), "group": .string("Accounts"),
            "account": .string("pat"), "control": .string("toggle"), "choices": .array([]), "value": .bool(true)
        ]
        await fake.engine.setSettingsAnswer(.object(["snapshot": .object(["fields": .array([.object(switchOn)])])]))
        let app = AppModel(client: AppModel.engineClient(fake.engine), host: FakeEngineHost())
        app.push.notifyPermission = { true }
        await app.startEngine()
        let model = try #require(app.setup.setupModel())
        await model.open(url)
        await model.enter(Self.typed)
        await model.restore()
        try await waitUntil { fake.state.pushRenewals > 0 }
    }

    /// A file the engine finds damaged, or of a newer version, says it cannot be opened.
    @Test func aDamagedFileIsUnreadable() async throws {
        let fake = FakeSetup()
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        fake.change { $0.file = Data("another file".utf8) }
        let model = try await Self.model(fake)
        await model.open(url)
        await model.enter(Self.typed)
        #expect(model.state == .unreadable)
    }

    @Test func restoredAccountsThatNotifyAskForPermissionOnce() async throws {
        let asked = Asked()
        let fake = FakeSetup()
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        let model = try await Self.model(fake, notices: SetupNotices(anyOn: { true }, ask: { asked.ask() }))
        await model.open(url)
        await model.enter(Self.typed)
        await model.restore()
        #expect(asked.times == 1)

        let quiet = Asked()
        let silent = try await Self.model(FakeSetup(), notices: SetupNotices(anyOn: { false }, ask: { quiet.ask() }))
        await silent.open(url)
        await silent.enter(Self.typed)
        await silent.restore()
        #expect(quiet.times == 0)
    }

    /// Something in the setup that can never go in the file is told apart from a failure worth
    /// trying again.
    @Test func aFileThatCanNeverBeMadeIsToldApartFromOneToTryAgain() async throws {
        func export(failing failure: String) async throws -> ExportState {
            let fake = FakeSetup()
            fake.change { $0.exportFailure = failure }
            let model = try await Self.model(fake)
            defer { model.dismissed() }
            return await model.export(purpose: .backup)
        }
        #expect(try await export(failing: "tooLarge") == .cannotBeMade)
        #expect(try await export(failing: "malformed") == .cannotBeMade)
        #expect(try await export(failing: "") == .failed)
    }

    @Test func droppingTheModelDeletesTheExport() async throws {
        func exported() async throws -> URL? {
            let model = try await Self.model(FakeSetup())
            guard case .file(let url, _) = await model.export(purpose: .backup) else { return nil }
            #expect(FileManager.default.fileExists(atPath: url.path))
            return url
        }
        let url = try #require(try await exported())
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aFileLargerThanASetupFileCanBeIsUnreadable() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("large.outwright-setup")
        try Data(count: EngineClient.setupFileLimit + 1).write(to: url)
        let model = try await Self.model(FakeSetup())
        await model.open(url)
        #expect(model.state == .unreadable)
    }

    /// The engine's list suggests words for the one being typed; none once it is done, and none of a
    /// word typed in full.
    @Test func suggestionsCompleteTheWordBeingTyped() async throws {
        let fake = FakeSetup()
        let model = try await Self.model(fake)
        let suggestions = await model.suggestions(for: "abacus abd")
        #expect(!suggestions.isEmpty)
        #expect(suggestions.allSatisfy { $0.hasPrefix("abd") })
        #expect(await model.suggestions(for: "abacus ").isEmpty)
        #expect(await model.suggestions(for: "abacus").isEmpty)
        #expect(await fake.engine.commands.filter { $0.command == "setup.words" }.map { $0.params["prefix"] }
            == ["abd", "abacus"])
    }
}
