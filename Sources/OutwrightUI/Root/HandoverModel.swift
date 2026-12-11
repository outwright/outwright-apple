// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
import OutwrightClient
public import OutwrightHandover

/// The handover's one screen: the app is moving to its new engine and fetching the mail again,
/// then it has; or what the old version kept could not all be moved, and the app goes on with what
/// it has, trying again later.
public enum HandoverScreen: Sendable, Equatable {
    case moving
    case moved
    case notMoved
}

/// How a try of the handover ended.
enum HandoverOutcome: Equatable {
    /// Everything reached the engine.
    case done
    /// The engine was suspended or lost on the way: not a failure, tried again at the next resume.
    case interrupted
    /// It failed; `retrying` false when trying again cannot mend it (the engine does not read a part).
    case failed(retrying: Bool)
}

/// The keys the handover keeps its own progress under, in `HandoverModel.defaults`.
enum HandoverKeys {
    /// How many tries failed, over the app's starts.
    static let failures = "handoverFailures"
    /// The steps that went through, so a try again does not do them twice (a setting the owner
    /// changed meanwhile stays as the owner set it).
    static let steps = "handoverSteps"
    /// What the handover carries beyond the setup file, waiting for the engine's folders and
    /// calendars (`HandoverCarry`).
    static let carry = "handoverCarry"
}

/// The handover from the Swift engine on a phone upgraded from it (`run`): its state and its one
/// screen. `AppModel.handover`.
@Observable @MainActor
public final class HandoverModel: AppDomain {
    @ObservationIgnored weak var app: AppModel?
    /// What reads the Swift engine's data on a phone upgraded from it; nil where there is none to
    /// read (the sample, a test).
    @ObservationIgnored public var reader: (any OldSetupReading)?
    /// The one screen of the handover, while it is up.
    public internal(set) var screen: HandoverScreen?
    /// The Swift engine's data is still there: read and not yet handed over (it waits for the
    /// keychain, or its import failed and is tried again), so Add account is not offered meanwhile.
    public internal(set) var pending = false
    @ObservationIgnored var running = false
    /// The handover is done (nothing left, or all handed over and removed), or it gave up until the
    /// next start.
    @ObservationIgnored var completed = false
    @ObservationIgnored var gaveUp = false
    @ObservationIgnored var carryRunning = false
    /// Where the app keeps the settings the handover clears.
    @ObservationIgnored public var defaults: UserDefaults = .standard

    init() {}

    /// A phone that may hold what an earlier version kept, whose handover has not yet run to its end:
    /// until it has, the engine having no account says nothing about the owner having none.
    var outstanding: Bool {
        (app?.capabilities.handover ?? false) && reader != nil && !completed && !gaveUp
    }
}

extension HandoverModel {
    /// How many failed tries the handover makes before it lets the app go on with what the engine
    /// has (the old store kept; each later start tries once more).
    static let tries = 3

    /// The phone was upgraded from the Swift engine: what that left (accounts, keys, certificates,
    /// settings and push registrations, favourite folders, how senders are sorted, the calendars
    /// shown) is read once and handed to the engine, which fetches the rest again on its own. The
    /// owner is asked nothing: the one screen shows while it moves, with OK. Every other thing the
    /// Swift engine kept (messages, the outbox, pending changes) is dropped with its store. Once the
    /// engine has it all, the store and the Swift engine's keychain items go. Anything failing, or
    /// skipped by the engine, keeps them all, and the next start (or the phone's unlock, for a
    /// keychain that could not be read yet, or the return to the front, for a try cut short) tries
    /// again; what the engine already has is not added twice, and what went through is not done
    /// again. After `tries` failed tries, or one trying again cannot mend, the screen says
    /// so and the app goes on with what the engine has. Run at every engine start; nothing happens
    /// on a phone with nothing left.
    public func run() async {
        guard let app, app.capabilities.handover, let reader, !running, !completed, !gaveUp,
            app.engineStatus == .ready, !app.engineSuspended
        else { return }
        running = true
        defer { running = false }
        guard let setup = await read(reader) else { return }
        pending = true
        if setup.accounts > 0, screen == nil, failures < Self.tries {
            screen = .moving
        }
        switch await handOver(setup) {
        case .interrupted:
            return
        case .failed(let retrying):
            failed(retrying: retrying, accounts: setup.accounts)
            return
        case .done:
            break
        }
        app.phoneExport?.records.takeHandover(setup.phoneContacts)
        guard case .success = await Self.removeOldSetup(reader) else {
            failed(retrying: true, accounts: setup.accounts)
            return
        }
        pending = false
        completed = true
        forgetProgress()
        // The accounts are here now: a first run's Add account, open over them, gives way.
        if app.isAddingAccount, app.addingFirstAccount, !app.setup.firstRunHeld {
            app.isAddingAccount = false
        }
        if screen == .moving {
            screen = .moved
        }
    }

    /// What the Swift engine left, read; nil when there is nothing to hand over now: nothing left
    /// (done), the keychain locked (kept for the unlock), or the store unreadable (a failed try).
    private func read(_ reader: any OldSetupReading) async -> OldSetup? {
        switch await Self.readOldSetup(reader) {
        case .success(let read?):
            return read
        case .success(nil):
            pending = false
            completed = true
            forgetProgress()
        case .failure(.locked):
            pending = true
        case .failure:
            pending = true
            failed(retrying: true, accounts: nil)
        }
        return nil
    }

    /// The handover's screen is closed (its OK).
    public func seen() {
        screen = nil
        app?.showFirstRunIfNoAccount()
    }

    /// The phone was unlocked: a handover that waited for its keychain goes on.
    public func protectedDataBecameAvailable() async {
        guard pending else { return }
        await run()
        await app?.reloadEngineAccounts()
        await applyCarry()
    }

    /// How many tries of the handover failed so far, over the app's starts.
    var failures: Int {
        defaults.integer(forKey: HandoverKeys.failures)
    }

    /// A try failed: counted, and after the last try (or at once, when trying again cannot mend
    /// it) the app goes on with what the engine has, the old store kept for a later start; the
    /// screen says so the first time. `accounts` nil: the old setup could not be read, so what it
    /// holds is not known, and the screen says so too.
    func failed(retrying: Bool, accounts: Int?) {
        let before = failures
        let count = retrying ? before + 1 : max(before + 1, Self.tries)
        defaults.set(count, forKey: HandoverKeys.failures)
        guard count >= Self.tries else { return }
        gaveUp = true
        pending = false
        if before < Self.tries, (accounts ?? 1) > 0 || screen == .moving {
            screen = .notMoved
        } else if screen == .moving {
            screen = nil
        }
        app?.showFirstRunIfNoAccount()
    }

    /// The handover's own progress is forgotten: it is done.
    func forgetProgress() {
        defaults.removeObject(forKey: HandoverKeys.failures)
        defaults.removeObject(forKey: HandoverKeys.steps)
    }

    /// Whether a step of the handover went through in an earlier try.
    func stepDone(_ step: String) -> Bool {
        (defaults.stringArray(forKey: HandoverKeys.steps) ?? []).contains(step)
    }

    func markStep(_ step: String) {
        var steps = defaults.stringArray(forKey: HandoverKeys.steps) ?? []
        guard !steps.contains(step) else { return }
        steps.append(step)
        defaults.set(steps, forKey: HandoverKeys.steps)
    }

    /// The setup file to `setup.import` in its handover mode, each setting the engine acts on, how
    /// each sender is sorted, the push registry, and what waits for the engine's folders and
    /// calendars, each step but the import once: a try again does only what did not go through. A
    /// report that skipped anything but what is here already is a failure; one the engine does not
    /// read (not in this build) cannot be mended by trying again.
    func handOver(_ setup: OldSetup) async -> HandoverOutcome {
        guard let app else { return .interrupted }
        let client = app.client
        do throws(ClientError) {
            // Brought again on every try: the engine keeps what it has and fills in only what is
            // missing, so a try again never takes back what the owner changed meanwhile.
            let report = try await client.importSetupHandover(setup.file, passphrase: setup.passphrase)
            if let retrying = Self.failure(in: report) { return .failed(retrying: retrying) }
            try await handOnce("settings") { () throws(ClientError) in
                try await Self.setSettings(setup.settings, on: client)
            }
            try await handOnce("senders") { () throws(ClientError) in
                for (address, focus) in setup.senderOverrides.sorted(by: { $0.key < $1.key }) {
                    try await client.focus(senderAddress: address, to: focus == .focused ? .focused : .other)
                }
            }
            if let push = setup.push {
                try await handOnce("push") { () throws(ClientError) in try await Self.importPush(push, on: client) }
            }
            if !stepDone("carry") {
                keepCarry(HandoverCarry(favorites: setup.favorites, calendarView: setup.calendarView))
                forgetOldViewState()
                markStep("carry")
            }
            return .done
        } catch {
            if error == .closed { app.engineLost(client) }
            if error == .closed || app.engineSuspended { return .interrupted }
            if case .engine(code: "cancelled", _, _) = error { return .interrupted }
            return .failed(retrying: true)
        }
    }

    /// Runs a step of the handover unless an earlier try did, and marks it done.
    private func handOnce(_ step: String, _ body: () async throws(ClientError) -> Void) async throws(ClientError) {
        guard !stepDone(step) else { return }
        try await body()
        markStep(step)
    }

    /// Each setting the engine acts on; one it refuses is left as the engine has it.
    private static func setSettings(
        _ settings: [String: OldSetting], on client: EngineClient
    ) async throws(ClientError) {
        for (key, value) in settings.sorted(by: { $0.key < $1.key }) {
            do throws(ClientError) {
                switch value {
                case .bool(let isOn): try await client.setSetting(key, to: isOn)
                case .text(let text): try await client.setSetting(key, to: text)
                }
            } catch {
                if error == .closed { throw error }
            }
        }
    }

    /// The push registry; a build without push has none to keep.
    private static func importPush(_ push: Data, on client: EngineClient) async throws(ClientError) {
        do throws(ClientError) {
            try await client.importPushRegistry(push)
        } catch {
            guard case .engine(code: "push_not_offered", _, _) = error else { throw error }
        }
    }

    /// Whether the import's report says the handover failed: nil when everything came (or was here
    /// already); true when trying again may mend it (an item failed, a secret or a switch did not
    /// come along), false when it cannot (the engine does not read an item's part or provider).
    static func failure(in report: SetupReport) -> Bool? {
        let skipped = report.skipped.filter { $0.reason != .alreadyHere }
        if skipped.contains(where: { $0.reason == .notInThisBuild }) { return false }
        if !skipped.isEmpty || !report.signInAgain.isEmpty || !report.notificationsOff.isEmpty { return true }
        return nil
    }

    /// What the phone kept by the Swift store's numbers, which name nothing on the engine: the
    /// calendars shown and their colours (carried by where they are, `HandoverCarry`), and the
    /// recent items of search.
    func forgetOldViewState() {
        for key in [SettingsKeys.shownCalendars, SettingsKeys.calendarColors, RecentSearches.itemsKey] {
            defaults.removeObject(forKey: key)
        }
    }

    /// The reading, away from the main actor: the store is read and the file sealed there.
    nonisolated static func readOldSetup(_ reader: any OldSetupReading) async -> Result<OldSetup?, HandoverError> {
        await Task.detached {
            do throws(HandoverError) {
                return .success(try reader.readOldSetup())
            } catch {
                return .failure(error)
            }
        }.value
    }

    nonisolated static func removeOldSetup(_ reader: any OldSetupReading) async -> Result<Void, HandoverError> {
        await Task.detached {
            do throws(HandoverError) {
                try reader.removeOldSetup()
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
    }
}
