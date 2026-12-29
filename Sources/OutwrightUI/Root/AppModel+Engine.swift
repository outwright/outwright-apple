// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient

/// Why the engine's host could not do what it was asked; its words carry no secret.
public struct EngineHostFailure: Error, Sendable, Equatable {
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }
}

/// The engine inside the app: its owner pipe and its lifecycle around iOS's suspension. The app
/// gives the Go engine's host; a test gives one in memory.
public protocol EngineHosting: Sendable {
    /// A new owner connection to the engine.
    func connection() async throws(EngineHostFailure) -> any EngineConnection
    /// Readies the engine for iOS to suspend the app: what runs gets `grace` to end.
    func suspend(grace: Duration) async throws(EngineHostFailure)
    /// Undoes `suspend`.
    func resume() async throws(EngineHostFailure)
    /// The engine ended its connection by itself: closes and drops it, so the next connection asked
    /// for starts a new one. False where the host starts none of its own.
    func discard() async -> Bool
}

extension EngineHosting {
    public func discard() async -> Bool { false }
}

/// Whether the engine answers.
public enum EngineStatus: Sendable, Equatable {
    /// The protocol is being opened.
    case starting
    case ready
    /// The engine's connection ended: a screen shows its error state until the next start reaches
    /// the engine again.
    case gone
}

extension AppModel {
    /// How long a background task gives the engine to end what runs before it is suspended, when
    /// the app is not told: under the half minute iOS gives.
    public static let engineGrace = Duration.seconds(25)

    /// The protocol client this app speaks to the engine with, on `connection`; `name` is the app's
    /// own (the Mac passes `outwright-mac`), and `confirms` answers the daemon's confirms put outside
    /// any job (the Mac's).
    public static func engineClient(
        _ connection: any EngineConnection, name: String = "outwright-ios", confirms: OwnerConfirms? = nil
    ) -> EngineClient {
        let version = EngineBuild.version
        guard let confirms else { return EngineClient(connection: connection, name: name, version: version) }
        return EngineClient(connection: connection, name: name, version: version) { ask in await confirms.ask(ask) }
    }

    /// Opens the protocol on the engine and reads what the screens on it show: the accounts. The
    /// engine is told the phone's zone first. A failure leaves the engine `gone`.
    public func startEngine() async {
        _ = await startEngine(inBackground: { false }, toBackground: { _ in })
    }

    /// As above; with the app in the background (`inBackground`), no change of scene suspends the
    /// engine (#332), so `toBackground` sends it there (the app's trip to the background) as soon as
    /// it answers, or fails to: the reading runs beside the trip and is cut short, read again on the
    /// return to the front. True when an engine that answered was sent.
    func startEngine(inBackground: () -> Bool, toBackground: @MainActor (AppModel) -> Void) async -> Bool {
        engineStatus = .starting
        engineKnowsZone = false
        let client = client
        let hello: Handshake
        do throws(ClientError) {
            hello = try await client.start()
        } catch {
            engineLost(client)
            // The engine the connection started may run all the same.
            if inBackground() { toBackground(self) }
            return false
        }
        // The client may have been replaced while it started.
        guard client === self.client, engineStatus == .starting else { return false }
        engineTakesAppForOwner = hello.owner
        let events = await client.broadcasts()
        engineWatch?.cancel()
        engineWatch = Task { [weak self] in
            for await event in events {
                self?.engineBroadcast(event)
            }
            // The broadcasts end only with the connection.
            self?.engineEnded(client)
        }
        engineStatus = .ready
        push.tokenHanded = false
        let sent = inBackground()
        if sent { toBackground(self) }
        await engineAnswered()
        return sent
    }

    /// The phone's launch on its engine: started, the badge counted, push moved over where the
    /// offering leaves it out, and APNs's `token` handed when it has come by then. The badge never
    /// waits for push's work, which may wait long on a renewal (#306).
    /// A launch with the app in the background (`inBackground`, whatever iOS launched it for) sends
    /// the engine there with `toBackground` as soon as it answers, so no file stays locked when iOS
    /// suspends the app (#332). The badge and push's work then wait for the return to the front, as
    /// a suspended engine answers none of it.
    public func launchOnEngine(
        token: @escaping () -> Data?, defaults: UserDefaults = .standard,
        inBackground: () -> Bool = { false }, toBackground: @MainActor (AppModel) -> Void = { _ in }
    ) async {
        let sent = await startEngine(inBackground: inBackground, toBackground: toBackground)
        let followUps: @MainActor () async -> Void = { [weak self] in
            guard let self else { return }
            showBadge(defaults: defaults)
            await push.movePushToLocalWhereNotIncluded()
            if let token = token() { await push.pushTokenArrived(token) }
        }
        if sent && engineSuspended {
            launchFollowUps = followUps
        } else {
            await followUps()
        }
    }

    /// Reads the engine's accounts again, and each one's settings; with none, and the app on
    /// screen, Add account opens. The account in view, removed, gives way to every Inbox.
    public func reloadEngineAccounts() async {
        guard let (accounts, leaving) = await readAccounts() else { return }
        heldAccounts = accounts
        engineLeaving = leaving
        engineAccountsRead = true
        for account in accounts where Self.hasSynced(account.sync.state) {
            syncedOnce.insert(account.id)
        }
        let ids = Set(accounts.map(\.id))
        accountDetails = accountDetails.filter { ids.contains($0.key) }
        syncedOnce.formIntersection(ids)
        if let id = settingsAccount, !ids.contains(id) { settingsPlace = nil }
        leaveAccountsNotShown()
        showFirstRunIfNoAccount()
        await reloadAccountDetails()
    }

    /// The folder in view, of an account removed or turned off here, gives way to every Inbox.
    func leaveAccountsNotShown() {
        let shown = Set(engineAccounts.map(\.id))
        if case .folder(let folder) = scope, let account = engineFolders.first(where: { $0.id == folder })?.account,
            !shown.contains(account) {
            openAllInboxes()
        }
    }

    /// Reads each account's settings again (`accounts.get`); `only` one account's. An account
    /// whose read fails keeps what was read before.
    public func reloadAccountDetails(only id: String? = nil) async {
        let ids = id.map { [$0] } ?? heldAccounts.map(\.id)
        // Together: a slow account never holds the others back.
        let reads = ids.map { account in
            Task {
                let read = await onEngine { client throws(ClientError) in try await client.accountDetails(account) }
                if let read { accountDetails[account] = read }
            }
        }
        for read in reads { await read.value }
    }

    /// Whether a sync state says a sync has ended (well or not).
    static func hasSynced(_ state: EngineSyncState?) -> Bool {
        switch state {
        case .synced, .offline, .error, .signInNeeded: true
        case .syncing, nil: false
        }
    }

    /// Whether the app's engine runs (not suspended), so background work goes through it rather than
    /// the one-shot engine.
    public var isEngineRunning: Bool {
        engineStatus == .ready && !engineSuspended
    }

    /// The way the build's modules reach the engine: always through the app's current client.
    public var engine: EngineReach {
        EngineReach(app: self)
    }

    /// Runs `body` on the engine once it answers (a call made before that waits for it, one made
    /// during a change of mode is held by the engine); nil when the call failed or its task was
    /// cancelled. A closed connection leaves the engine `gone`.
    @discardableResult
    func onEngine<Answer: Sendable>(
        _ body: @Sendable (EngineClient) async throws(ClientError) -> Answer
    ) async -> Answer? {
        guard await engineThere() else { return nil }
        let client = client
        do throws(ClientError) {
            return try await body(client)
        } catch {
            if error == .closed { engineEnded(client) }
            return nil
        }
    }

    /// Brings `area` in step on the engine.
    func refreshOnEngine(_ area: RefreshArea) async {
        await onEngine { client throws(ClientError) in try await client.refresh(area: area) }
    }

    /// The return to the front: the engine resumed, and reached again when it was gone.
    func engineToFront() async {
        do throws(EngineHostFailure) {
            try await host.resume()
        } catch {
            // Still suspended, every command would wait: the screens say the engine is gone.
            engineSuspended = false
            await client.pauseAnswers(false)
            engineLost(client)
            return
        }
        engineSuspended = false
        await client.pauseAnswers(false)
        guard engineStatus == .gone else {
            guard engineStatus == .ready else { return }
            // A change of the connection while suspended reached no engine.
            await tellEngineTheConnection(again: false)
            if engineStartedAgainOnResume {
                await engineAnswered()
            } else {
                // What the lists asked while suspended went unanswered: each lists again.
                engineAnsweredAgain()
            }
            return
        }
        do throws(EngineHostFailure) {
            // The new client says it is what the last one said (the phone, or the Mac).
            client = Self.engineClient(try await host.connection(), name: client.name, confirms: ownerConfirms)
        } catch {
            return
        }
        await startEngine()
    }

    /// The trip to the background: the engine suspended within `grace`, so no file stays locked when
    /// iOS suspends the app, whether or not it was answering.
    func engineToBackground(grace: Duration, generation: Int? = nil) async {
        // A return since this trip was queued has already resumed the engine: suspending it now
        // would stop what that return started.
        let generation = generation ?? phaseGeneration
        guard generation == phaseGeneration else { return }
        engineSuspended = true
        await client.pauseAnswers(true)
        guard generation == phaseGeneration else { return }
        engineSuspensions &+= 1
        engineRestarts = 0
        // Work outliving its grace may still hold a store connection, let go as it ends.
        engineHeldFiles = (try? await host.suspend(grace: grace)) == nil
    }

    /// The connection of an engine that answered ended. The one in the app ends it only by closing
    /// itself (a removed device's, for its next start to erase it): it is dropped and, in front, a
    /// new one started at once, else at the return to the front.
    func engineEnded(_ client: EngineClient) {
        guard client === self.client else { return }
        let answered = engineStatus == .ready
        engineLost(client)
        guard answered, !capabilities.reachesDaemon, !usage.view.quitting, engineRestarts < Self.engineRestartLimit
        else { return }
        engineRestarts += 1
        let host = host
        Task {
            guard await host.discard(), !engineSuspended, engineStatus == .gone else { return }
            await returnToFront().value
        }
    }

    /// How often an engine that closed itself is started again before the app next goes to the
    /// background: one that keeps closing is left gone.
    static let engineRestartLimit = 3

    /// The connection of `client` ended; a later client's does not count.
    func engineLost(_ client: EngineClient) {
        guard client === self.client else { return }
        engineWatch?.cancel()
        engineWatch = nil
        engineStatus = .gone
        // What the engine was doing is not known while it is gone; a new connection is told again.
        engineActivity = [:]
        reachDaemonAgain()
    }

    /// A daemon that went is reached again, where the app reaches one (the Mac), without waiting
    /// for the app's return to the front: after each of `reconnectDelays` in turn, until it answers,
    /// the attempts run out or the app quits. Never while attempts are already being made.
    func reachDaemonAgain() {
        guard capabilities.reachesDaemon, engineReconnect == nil, !usage.view.quitting else { return }
        let delays = reconnectDelays
        engineReconnect = Task { [weak self] in
            defer { self?.engineReconnect = nil }
            for delay in delays {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled, !self.usage.view.quitting, self.engineStatus == .gone else { return }
                self.engineReconnects &+= 1
                // In turn with the returns to the front, which reach it too.
                await self.returnToFront().value
                if self.engineStatus != .gone { return }
            }
        }
    }

    /// The attempts to reach the daemon again end (the app quits).
    func stopReachingDaemon() {
        engineReconnect?.cancel()
        engineReconnect = nil
    }

    /// A broadcast: an account's sync state shown as it moves (one the list lacks reads it again),
    /// mail and folders handed to the lists, and the calendar's and contacts' changes to what shows
    /// them.
    func engineBroadcast(_ event: EngineEvent) {
        if event.type == EngineEvent.overflowed.type {
            broadcastsLost()
            return
        }
        if event.type == "mail" || event.type == "folders" {
            mailBroadcast(event)
            if event.type == "mail" { cardsChanged(.mail) }
            return
        }
        if event.type == "calendar" {
            calendarChanges &+= 1
            // An upgrade's calendars shown and coloured, once the engine has them.
            if handover.carry != nil { Task { await handover.applyCarry() } }
            cardsChanged(.events)
            return
        }
        if otherBroadcast(event) { return }
        guard event.type == "sync", let id = event.payload?["account"]?.string,
            let sync = event.payload?.decode(AccountSync.self)
        else { return }
        reloads.toldSync(sync, account: id)
        guard let index = heldAccounts.firstIndex(where: { $0.id == id }) else {
            Task { await reloadEngineAccounts() }
            return
        }
        syncMoved(index, to: sync)
    }

    /// A broadcast of the contacts, the work, the blocked senders or what wants attention; false for
    /// any other.
    private func otherBroadcast(_ event: EngineEvent) -> Bool {
        switch event.type {
        case "contacts": contactsBroadcast(event)
        case "activity": activityBroadcast(event)
        case "blocked_senders": blockedSendersChanges &+= 1
        case "push": push.pushBroadcast(event.pushChanges)
        // A fault of ours the engine found: reported like the app's own.
        case "fault":
            if let fault = event.faultBroadcast {
                modules.faults?.report(Fault(kind: fault.kind, detail: fault.detail))
            }
        // Read again, one look at a time: a burst of them is one look more.
        case "attention": lookAgainAtAttention()
        default: return false
        }
        return true
    }

    /// The engine's work changed: the status line and the lists follow it.
    func engineActivityChanged() {
        workStatus.observe(workSummary)
        for entry in mailListeners { entry.listener?.activityChanged() }
    }

    /// An account's work as the engine tells it: kept for the status line, none at rest.
    private func activityBroadcast(_ event: EngineEvent) {
        guard let activity = event.payload?.decode(AccountActivity.self) else { return }
        if activity.work.isEmpty {
            engineActivity[activity.account] = nil
        } else if engineActivity[activity.account] != activity {
            engineActivity[activity.account] = activity
        }
    }

    /// An account synced anew from nothing (reset): the mail it brings back is not told as new mail,
    /// so every list reads what it shows now, and again once its next sync ends (a first sync again).
    func syncedAnew(_ id: String) {
        syncedOnce.remove(id)
        mailListeners.removeAll { $0.listener == nil }
        for entry in mailListeners { entry.listener?.firstSyncEnded(account: id) }
    }

    /// An account's sync state moved: shown, and what its ending may change is read again.
    private func syncMoved(_ index: Int, to sync: AccountSync) {
        let id = heldAccounts[index].id
        let before = heldAccounts[index].sync.state
        heldAccounts[index].sync = sync
        let firstSync = Self.hasSynced(sync.state) && !syncedOnce.contains(id)
        if Self.hasSynced(sync.state) { syncedOnce.insert(id) }
        if firstSync {
            Task {
                await reloadEngineFolders()
                mailListeners.removeAll { $0.listener == nil }
                for entry in mailListeners { entry.listener?.firstSyncEnded(account: id) }
                // A first sync looks for the contacts' and calendar's servers: one found outside
                // the domain waits for a yes. Later syncs are told by the `attention` broadcast.
                await updateAttention()
            }
        }
        if sync.state == .synced { usage.mailRefreshed() }
        // The sign-in's banner follows the state at once; the rest of attention is the engine's to tell.
        if sync.state != before, sync.state == .signInNeeded || before == .signInNeeded {
            Task { await updateAttention() }
        }
    }
}
