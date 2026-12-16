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
        engineStatus = .starting
        engineKnowsZone = false
        let client = client
        let hello: Handshake
        do throws(ClientError) {
            hello = try await client.start()
        } catch {
            engineLost(client)
            return
        }
        // The client may have been replaced while it started.
        guard client === self.client, engineStatus == .starting else { return }
        engineTakesAppForOwner = hello.owner
        modules.usage?.engineStarted(version: hello.version)
        let events = await client.broadcasts()
        engineWatch?.cancel()
        engineWatch = Task { [weak self] in
            for await event in events {
                self?.engineBroadcast(event)
            }
            // The broadcasts end only with the connection.
            self?.engineLost(client)
        }
        engineStatus = .ready
        push.tokenHanded = false
        await engineAnswered()
    }

    /// The phone's launch on its engine: started, the badge counted, push moved over where the
    /// offering leaves it out, and APNs's `token` handed when it has come by then. The badge never
    /// waits for push's work, which may wait long on a renewal (#306).
    public func launchOnEngine(token: () -> Data?, defaults: UserDefaults = .standard) async {
        await startEngine()
        showBadge(defaults: defaults)
        await push.movePushToLocalWhereNotIncluded()
        if let token = token() { await push.pushTokenArrived(token) }
    }

    /// What the app reads and tells once the engine answers: an upgrade's handover, the accounts
    /// and folders read, the lists listing; then what they do not depend on told (the connection,
    /// the bell, the signature), each a round trip the lists never wait for (#311), and the push
    /// token handed beside it all (#305). A suspension meanwhile (the app started in the
    /// background, or left soon after) makes most of it do nothing: it is marked to run again at
    /// the next return to the front.
    func engineAnswered() async {
        let suspensions = engineSuspensions
        engineStartCutShort = false
        // Taking the token waits for a renewal under way on the engine, which may call the relay.
        push.handPushTokenInTurn()
        // An upgrade's handover first: the accounts it brings are the ones read next.
        await handover.run()
        // Another reading is still handing over: it reads the accounts once they are all here.
        let readingNow = !handover.running
        // The engine keeps the phone's zone only while it runs, and lays the events out in it: told
        // before the accounts are read, which the calendar reads on, and before the screens load.
        await tellEngineTheZone()
        engineKnowsZone = true
        if readingNow {
            await reloadEngineAccounts()
            await reloadEngineFolders()
        }
        // A list made before the engine answered (at launch) lists now.
        if readingNow { engineAnsweredAgain() }
        await tellEngineTheConnection(again: true)
        await push.tellEngineTheBell()
        await settings.tellEngineTheDefaultSignature()
        guard readingNow else { return }
        // Once shown, the badge is counted on the engine that answers now: a daemon reached late
        // or restarted counted nothing meanwhile, and may have lost the Focused setting.
        countBadge(tellingFocus: true)
        await followPhoneExports()
        // What needs the owner's attention, read once here; then on the engine's `attention`.
        lookAgainAtAttention()
        push.askToNotifyIfAnyOn()
        engineStartCutShort = engineSuspended || engineSuspensions != suspensions
    }

    /// The engine answers again (started, or resumed): every list reads again what it may have
    /// asked in vain, and the screens keyed on `engineAnswers` load.
    func engineAnsweredAgain() {
        engineAnswers &+= 1
        // A removal the suspension cut off goes on.
        Task { await settings.finishRemovals() }
        mailListeners.removeAll { $0.listener == nil }
        for entry in mailListeners { entry.listener?.engineStarted() }
    }

    /// Whether a return to the front reads again what a start reads: that reading was cut short,
    /// or an upgrade's handover has not gone through yet.
    var engineStartedAgainOnResume: Bool {
        engineStartCutShort || handover.outstanding
    }

    /// Reads the engine's accounts again, and each one's settings; with none, and the app on
    /// screen, Add account opens. The account in view, removed, gives way to every Inbox.
    public func reloadEngineAccounts() async {
        guard let list = await onEngine({ client throws(ClientError) in try await client.accountList() }) else {
            return
        }
        let accounts = list.accounts
        engineAccounts = accounts
        engineLeaving = list.leaving
        engineAccountsRead = true
        for account in accounts where Self.hasSynced(account.sync.state) {
            syncedOnce.insert(account.id)
        }
        let ids = Set(accounts.map(\.id))
        accountDetails = accountDetails.filter { ids.contains($0.key) }
        syncedOnce.formIntersection(ids)
        if let id = settingsAccount, !ids.contains(id) { settingsPlace = nil }
        if case .folder(let folder) = scope, let account = engineFolders.first(where: { $0.id == folder })?.account,
            !ids.contains(account) {
            openAllInboxes()
        }
        showFirstRunIfNoAccount()
        await reloadAccountDetails()
        usage.feed()
    }

    /// Reads each account's settings again (`accounts.get`); `only` one account's. An account
    /// whose read fails keeps what was read before.
    public func reloadAccountDetails(only id: String? = nil) async {
        let ids = id.map { [$0] } ?? engineAccounts.map(\.id)
        for account in ids {
            let read = await onEngine { client throws(ClientError) in try await client.accountDetails(account) }
            guard let details = read else { continue }
            accountDetails[account] = details
        }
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

    /// Runs `body` on the engine while it answers and is not suspended; nil when it is not, or the
    /// call failed. A closed connection leaves the engine `gone`.
    @discardableResult
    func onEngine<Answer: Sendable>(
        _ body: @Sendable (EngineClient) async throws(ClientError) -> Answer
    ) async -> Answer? {
        guard engineStatus == .ready, !engineSuspended else { return nil }
        let client = client
        do throws(ClientError) {
            return try await body(client)
        } catch {
            if error == .closed { engineLost(client) }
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
            engineLost(client)
            return
        }
        engineSuspended = false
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
    func engineToBackground(grace: Duration) async {
        engineSuspended = true
        engineSuspensions &+= 1
        // Work outliving its grace may still hold a store connection, let go as it ends.
        engineHeldFiles = (try? await host.suspend(grace: grace)) == nil
    }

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
                let previous = self.phaseChange
                let change = Task {
                    await previous?.value
                    await self.engineToFront()
                }
                self.phaseChange = change
                await change.value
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
        if event.type == "contacts" {
            contactsBroadcast(event)
            return
        }
        if event.type == "activity" {
            activityBroadcast(event)
            return
        }
        if event.type == "attention" {
            // Read again, one look at a time: a burst of them is one look more.
            lookAgainAtAttention()
            return
        }
        guard event.type == "sync", let id = event.payload?["account"]?.string,
            let sync = event.payload?.decode(AccountSync.self)
        else { return }
        guard let index = engineAccounts.firstIndex(where: { $0.id == id }) else {
            Task { await reloadEngineAccounts() }
            return
        }
        syncMoved(index, to: sync)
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

    /// An account's sync state moved: shown, and what its ending may change is read again.
    private func syncMoved(_ index: Int, to sync: AccountSync) {
        let id = engineAccounts[index].id
        let before = engineAccounts[index].sync.state
        engineAccounts[index].sync = sync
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
