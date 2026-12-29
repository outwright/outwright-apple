// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import LocalAuthentication
public import Observation
public import OutwrightClient

/// How proving the owner is at the device ended.
public enum UnlockOutcome: Sendable, Equatable {
    case unlocked
    /// The owner cancelled, or did not prove who they are.
    case refused
    /// The device could not ask (its lock failed): worth trying again, and said so.
    case failed
}

/// Proving the owner is at the device (Face ID, Touch ID or the passcode) before secrets are read:
/// the system's, or a stand-in in tests.
public protocol DeviceUnlock: Sendable {
    func unlock(reason: String) async -> UnlockOutcome
}

/// The device owner's own check, with the passcode when biometrics fail or are not set up.
public struct SystemDeviceUnlock: DeviceUnlock {
    public init() {}

    public func unlock(reason: String) async -> UnlockOutcome {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // A device without a passcode has no lock to prove the owner with: whoever holds it
            // reads everything already.
            if error?.domain == LAErrorDomain && error?.code == LAError.passcodeNotSet.rawValue { return .unlocked }
            return .failed
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                ? .unlocked : .refused
        } catch {
            return Self.outcome(of: error)
        }
    }

    /// The owner cancelling (or not proving who they are) is a refusal; anything else is a failure.
    static func outcome(of error: any Error) -> UnlockOutcome {
        guard let error = error as? LAError else { return .failed }
        switch error.code {
        case .userCancel, .systemCancel, .appCancel, .userFallback, .authenticationFailed: return .refused
        default: return .failed
        }
    }
}

/// Backing up or moving the setup as a file, and restoring one, through the engine. The file made
/// lives only in the temporary directory and is removed when the model is dismissed; the passphrase
/// is never kept beyond the screen that shows it.
@MainActor @Observable
public final class SetupModel {
    public private(set) var state: RestoreState = .idle
    /// What a file made now would hold, read without a secret (`loadItems`).
    public private(set) var items: [SetupItem] = []
    /// What the file just made holds.
    public private(set) var exported: [SetupItem] = []
    /// The accounts (addresses, lower-cased) the owner leaves off this device; for a new list,
    /// those left off the last time.
    public internal(set) var leavingOff: Set<String> = []
    /// The accounts (addresses, lower-cased) the list says may not be left off: the kept setup is read on them.
    public internal(set) var fixedAccounts: Set<String> = []
    /// The difference the owner is being asked about, after the button, one at a time.
    public internal(set) var question: SetupQuestion?
    /// The owner tapped the button: the list is answered, and the engine asks what differs, then adds.
    public internal(set) var isAdding = false
    /// Resumed with the owner's answer to the list, while the engine waits for it.
    @ObservationIgnored var answeringList: CheckedContinuation<SetupAnswer, Never>?
    /// Resumed with the owner's answer to `question`.
    @ObservationIgnored var answering: CheckedContinuation<SetupAnswer, Never>?

    @ObservationIgnored let client: EngineClient
    @ObservationIgnored private let unlock: any DeviceUnlock
    @ObservationIgnored private let notices: SetupNotices
    @ObservationIgnored private let phoneContacts: SetupPhoneContacts
    /// This model's own folder for the file it makes.
    @ObservationIgnored let exportFolder: URL
    /// The file being restored, read once so a wrong passphrase can be tried again.
    @ObservationIgnored private var file: Data?
    /// Where the file being restored came from.
    @ObservationIgnored private var received: URL?
    /// Counts the files opened, so a read that ends after another file was opened is let go.
    @ObservationIgnored private var opens = 0
    /// The import of a file running in the engine.
    @ObservationIgnored private var importing: Task<Result<SetupReport, ClientError>, Never>?
    /// Resumed once the import shows its list or ends, for `enter` to return.
    @ObservationIgnored private var opened: CheckedContinuation<Void, Never>?
    /// Each import's number: what an earlier one answers or ends with changes nothing.
    @ObservationIgnored private var run = 0

    public init(
        client: EngineClient, unlock: any DeviceUnlock, notices: SetupNotices = .none,
        phoneContacts: SetupPhoneContacts = .none
    ) {
        self.client = client
        self.unlock = unlock
        self.notices = notices
        self.phoneContacts = phoneContacts
        exportFolder = Self.temporaryFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    /// A model that goes without being dismissed (its screen was closed) takes its file with it.
    deinit {
        try? FileManager.default.removeItem(at: exportFolder)
    }

    /// Where every setup model makes its files; what a model could not remove (the app was closed
    /// while one was shown) goes at the next launch (`LaunchCleanup`).
    nonisolated static var temporaryFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("OutwrightSetup", isDirectory: true)
    }

    /// The most a setup file can be.
    nonisolated static let maximumSize = EngineClient.setupFileLimit

    /// Removes the setup files iOS handed over that no restore will open, keeping those still to be
    /// restored.
    static func sweepHandedOver(inbox: URL?, keeping: [URL]) {
        guard let inbox,
            let handed = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
        else { return }
        let kept = Set(keeping.map { $0.resolvingSymlinksInPath().path })
        for file in handed where file.pathExtension == "outwright-setup" {
            guard !kept.contains(file.resolvingSymlinksInPath().path) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Reads what a file made now would hold, for the screen before the unlock.
    public func loadItems() async {
        items = (try? await client.setupItems()) ?? []
    }

    /// How far a passphrase being typed has got toward what the file needs; nil while the engine
    /// can't say.
    public func strength(of passphrase: String) async -> PassphraseStrength? {
        try? await client.passphraseStrength(passphrase)
    }

    /// Unlocks, then has the engine make the file with the passphrase the owner chose; without one
    /// nothing is unlocked or made.
    public func export(purpose: SetupPurpose, passphrase chosen: String) async -> ExportState {
        removeExport()
        guard !chosen.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .weakPassphrase }
        let reason = switch purpose {
        case .backup: L10n.string("Unlock to back up your accounts and keys.")
        case .move: L10n.string("Unlock to move your accounts and keys.")
        }
        switch await unlock.unlock(reason: reason) {
        case .unlocked: break
        case .refused: return .cancelled
        case .failed: return .failed
        }
        let made: SetupExport
        do throws(ClientError) {
            made = try await client.exportSetup(passphrase: chosen)
        } catch {
            if [.weakPassphrase, .notAPassphrase].contains(error.setupFailure) { return .weakPassphrase }
            return [.tooLarge, .malformed].contains(error.setupFailure) ? .cannotBeMade : .failed
        }
        let url = exportFolder.appendingPathComponent(Self.fileName(on: Date()))
        do {
            try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
            try made.file.write(to: url, options: Self.writing)
        } catch {
            removeExport()
            return .failed
        }
        exported = made.items
        return .file(url)
    }

    /// Encrypted at rest on the phone while it is locked, unless the share sheet has it open.
    private static var writing: Data.WritingOptions {
        #if os(iOS)
            [.withoutOverwriting, .completeFileProtectionUnlessOpen]
        #else
            [.withoutOverwriting]
        #endif
    }

    static func fileName(on date: Date) -> String {
        L10n.string("Outwright setup") + " " + date.formatted(.iso8601.year().month().day()) + ".outwright-setup"
    }

    /// Reads a setup file to restore, away from the main actor (Opening shows meanwhile); its
    /// passphrase is asked for next.
    public func open(_ url: URL) async {
        stopImport()
        file = nil
        received = url
        state = .idle
        opens &+= 1
        let number = opens
        let data = await Task.detached(priority: .userInitiated) { () -> Data? in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return Self.read(url)
        }.value
        guard number == opens else { return }
        guard let data else {
            state = .unreadable
            return
        }
        file = data
        state = .entry(problem: nil)
    }

    /// At most what a setup file can be; nothing for an empty or larger one.
    nonisolated static func read(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumSize + 1), !data.isEmpty, data.count <= maximumSize
        else { return nil }
        return data
    }

    /// Opens the file with what the owner typed: the engine reads it and asks the list, which shows
    /// as the preview; a wrong passphrase shows the entry again with what was wrong. Returns once
    /// either shows.
    public func enter(_ typed: String) async {
        guard case .entry = state, let file else { return }
        stopImport()
        state = .opening
        let run = run
        let (client, asks) = (client, asker(run))
        let importing = Task { () -> Result<SetupReport, ClientError> in
            do throws(ClientError) {
                return .success(try await client.importSetup(file, passphrase: typed, ask: asks))
            } catch {
                return .failure(error)
            }
        }
        self.importing = importing
        Task {
            let outcome = await importing.value
            await self.ended(outcome, run: run)
        }
        await withCheckedContinuation { opened = $0 }
    }

    /// The import showed its list or ended: `enter` returns.
    private func settled() {
        let waiting = opened
        opened = nil
        waiting?.resume()
    }

    /// The import ended before the button (the engine had nothing to list, or the file did not
    /// open). After the button, `restore` takes the outcome.
    private func ended(_ outcome: Result<SetupReport, ClientError>, run: Int) async {
        // After the button, `restore` took the outcome (and let the import go).
        guard self.run == run, !isAdding, importing != nil else { return }
        importing = nil
        answeringList = nil
        switch outcome {
        case .success(let report):
            // Nothing to list: what came was added at once.
            file = nil
            state = .report(await askForPhoneContacts(report))
            settled()
            await askForNotices()
        case .failure(let error):
            switch error.setupFailure {
            case .wrongPassphrase?: state = .entry(problem: .wrongPassphrase)
            case .notAPassphrase?: state = .entry(problem: .notTheWords)
            default: state = .unreadable
            }
            settled()
        }
    }

    /// The engine's question handler for an import: the list shows as the preview, waiting for the
    /// button; each difference as `question`, one at a time.
    private func asker(_ run: Int) -> SetupAsker {
        { [weak self] question in
            guard let self else { return .cancel }
            return await self.asked(question, run: run)
        }
    }

    private func asked(_ question: SetupQuestion, run: Int) async -> SetupAnswer {
        guard self.run == run else { return .cancel }
        if question.kind == .list {
            state = .preview(SetupPreview(question))
            settled()
        }
        return await choose(question)
    }

    /// Brings the preview here: the list is answered with the accounts left off, the engine asks
    /// each difference in turn (over the restoring screen), then adds, and the report shows. Added
    /// accounts that save their
    /// contacts to the phone ask for access to its Contacts once (refused, that goes off for
    /// them); restored accounts that notify ask the owner once for permission to.
    public func restore() async {
        guard case .preview = state, let importing, bringHere() else { return }
        state = .restoring
        let run = run
        let outcome = await importing.value
        guard self.run == run else { return }
        isAdding = false
        file = nil
        self.importing = nil
        guard case .success(let report) = outcome else {
            // The engine failed while adding: what it added is in its accounts all the same.
            state = .unreadable
            return
        }
        state = .report(await askForPhoneContacts(report))
        await askForNotices()
    }

    /// Of the accounts added with saving their contacts to the phone on, those the app saves ask for
    /// access to its Contacts once; refused, saving goes off for them and the report says so.
    func askForPhoneContacts(_ report: SetupReport) async -> SetupReport {
        var report = report
        let came = report.savesContactsToPhone.filter { $0.kind == .account }
        let saving = came.isEmpty ? [] : await phoneContacts.saving(came)
        if !saving.isEmpty, !(await phoneContacts.ask()) {
            // Only those really turned off: the report never says off for a switch still on.
            report.phoneContactsOff = await phoneContacts.turnOff(saving)
        }
        return report
    }

    /// After a restore's report: restored accounts that notify ask the owner once for permission to.
    public func askForNotices() async {
        guard case .report(let report) = state else { return }
        await askForNotices(after: report)
    }

    func askForNotices(after report: SetupReport) async {
        guard report.added.contains(where: { $0.kind == .account }), await notices.anyOn() else { return }
        _ = await notices.ask()
        // Their switches came on with them: push is set up now, not at the next renewal.
        await notices.pushUp()
    }

    /// The flow is over: an import still asking is stopped, the file made is removed, and so is the
    /// copy iOS handed over of one opened.
    public func dismissed() {
        stopImport()
        removeExport()
        file = nil
        if let received { Self.discardHandedOver(received) }
        received = nil
    }

    /// Stops the import still asking: its questions are answered cancel, so nothing is added.
    private func stopImport() {
        run += 1
        endQuestions()
        importing = nil
        settled()
    }

    private func removeExport() {
        try? FileManager.default.removeItem(at: exportFolder)
        exported = []
    }
}
