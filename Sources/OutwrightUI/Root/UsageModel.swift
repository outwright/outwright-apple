// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Observation
public import OutwrightClient

@Observable @MainActor final class UsageViewState {
    var active = false
    var rootVisible = false
    @ObservationIgnored var didLaunch = false
    @ObservationIgnored var didShowFirstScreen = false
    /// The Mac's Quit closed the sheets: the question is not put again unless the system refuses the quit.
    var quitting = false
}

/// What the owner did in the app, from a fixed list: the usage statistics count these and never what
/// they were done with.
public enum UsageSignal: Sendable, Equatable {
    case launchStarted, firstScreenShown
    case screen(Tab)
    case mailSent, searchSubmitted, eventCreated, contactCreated
}

/// What a build's usage statistics are fed from what the app sees, joined at app start
/// (`Modules.usage`): the composition adapts it to the build's own reporter. The shared code
/// feeds it and never names the module.
@MainActor public protocol UsageFeed: AnyObject {
    /// The app came to the front, or left it.
    func foreground(_ active: Bool)
    /// An account's mail was brought in step (the engine's sync told `synced`): the earliest the
    /// owner has seen the app work.
    func mailRefreshed()
    /// The accounts as the engine has them, with their servers (`accounts.get`), whenever they
    /// are read again while the app is in front.
    func accountsChanged(_ accounts: [EngineAccountDetails])
    /// The engine started this run and said its version (its handshake).
    func engineStarted(version: String)
    /// What the owner did.
    func record(_ signal: UsageSignal)
    /// Whether the servers are to be asked what they run: only with the owner's consent.
    var wantsSoftware: Bool { get }
    /// What an account's servers say they run (`accounts.software`), heard before the mail
    /// refresh that follows.
    func softwareFound(_ software: EngineServerSoftware, account: String)
}

extension UsageFeed {
    public func engineStarted(version: String) {}
    public func record(_ signal: UsageSignal) {}
    public var wantsSoftware: Bool { false }
    public func softwareFound(_ software: EngineServerSoftware, account: String) {}
}

/// Usage statistics and What's new: what the app feeds the build's usage module, the consent
/// question, and the release notes shown once a version. `AppModel.usage`.
@Observable @MainActor
public final class UsageModel: AppDomain {
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored let view = UsageViewState()
    /// The accounts whose servers were asked what they run, by account and servers.
    @ObservationIgnored var softwareAsked: Set<String> = []
    /// The asking under way, every account at once, which a mail refresh waits for.
    @ObservationIgnored var software: Task<Void, Never>?
    /// How long an answer given while the engine asks the servers waits before it is asked again.
    @ObservationIgnored var softwareRecheck: Duration = .seconds(2)
    public internal(set) var whatsNew: WhatsNewScreen?  // On screen; see `UsageModel+WhatsNew`.
    @ObservationIgnored public var whatsNewState = WhatsNewState()

    init() {}
}

extension UsageModel {
    func foreground(_ active: Bool) {
        guard view.active != active else { return }
        view.active = active
        app?.modules.usage?.foreground(active)
        if active {
            feed()
            if !view.didLaunch {
                view.didLaunch = true
                signal(.launchStarted)
            }
            if view.rootVisible { rootShown() }
        }
    }

    /// Hands the usage feed the accounts' settings as last read, while the app is in front; with
    /// the owner's consent, each account's servers are asked once what they run (again when its
    /// servers change, or when the ask failed).
    func feed() {
        guard view.active, let app, let usage = app.modules.usage else { return }
        let details = app.engineAccounts.compactMap { app.accountDetails[$0.id] }
        usage.accountsChanged(details)
        guard usage.wantsSoftware else { return }
        for account in details {
            let key = [account.id, account.imap.host, account.calendars.address ?? "", account.contacts.address ?? ""]
                .joined(separator: "\n")
            guard !softwareAsked.contains(key) else { continue }
            softwareAsked.insert(key)
            let id = account.id
            // Each account is asked at once: its engine check starts with its first ask.
            let ask = Task { [weak self] in
                guard let self else { return }
                let found = await askSoftware(account: id)
                guard let found else {
                    // Not asked after all: the next feed asks again.
                    softwareAsked.remove(key)
                    return
                }
                self.app?.modules.usage?.softwareFound(found, account: id)
            }
            let previous = software
            software = Task {
                await previous?.value
                await ask.value
            }
        }
    }

    /// What the account's servers say they run: an answer given while the engine asks them is
    /// asked again every `softwareRecheck` until they have answered, at most 60 times (two
    /// minutes, the engine's bound on a check), after which the last answer stands as it is; nil
    /// when the engine could not be asked.
    private func askSoftware(account id: String) async -> EngineServerSoftware? {
        var found: EngineServerSoftware?
        for attempt in 0...60 {
            if attempt > 0 {
                do { try await Task.sleep(for: softwareRecheck) } catch { return found }
            }
            guard let answer = await onEngine({ client throws(ClientError) in
                try await client.serverSoftware(account: id)
            }) else { return found }
            found = answer
            if !answer.checking { break }
        }
        return found
    }

    /// A mail sync ended well: the feed hears it once what the servers were asked has come.
    func mailRefreshed() {
        guard let asking = software else {
            app?.modules.usage?.mailRefreshed()
            return
        }
        Task { [weak self] in
            await asking.value
            self?.app?.modules.usage?.mailRefreshed()
        }
    }

    func rootShown() {
        view.rootVisible = true
        guard view.active, let app else { return }
        if !view.didShowFirstScreen {
            view.didShowFirstScreen = true
            signal(.firstScreenShown)
        }
        signal(.screen(app.selectedTab))
    }

    /// The owner changed section: counted once the first screen shows.
    func tabChanged() {
        guard view.active, view.rootVisible, let app else { return }
        signal(.screen(app.selectedTab))
    }

    /// Hands the usage feed what the owner did (it counts only with consent).
    func signal(_ signal: UsageSignal) {
        app?.modules.usage?.record(signal)
    }

    /// An upgrade's handover is on screen, or still to finish: nothing else is put to the owner meanwhile.
    var upgradeUnderWay: Bool {
        guard let handover = app?.handover else { return false }
        return handover.screen != nil || handover.pending || handover.outstanding
    }

    var canPresentConsent: Bool {
        guard let app else { return false }
        return view.active && view.rootVisible && !view.quitting && !app.isPresenting && !app.isDrawerOpen
            && app.signingIn.isEmpty && app.signInFailure == nil && !app.isAddingAccount && !upgradeUnderWay
            && app.modules.usagePresentation?.needsConsent == true
    }

    /// Only the owner's own dismissal is a decline. A sheet the app takes down (backgrounding, a sign-in
    /// or a sheet that opens) is shown again once the app can present it.
    func consentDismissed() {
        guard canPresentConsent, let app, app.modules.usagePresentation?.needsConsent == true else { return }
        app.modules.usagePresentation?.declined()
    }
}
