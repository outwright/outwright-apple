// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Observation

@Observable @MainActor final class UsageViewState {
    var active = false
    var rootVisible = false
    @ObservationIgnored var didLaunch = false
    @ObservationIgnored var didShowFirstScreen = false
    /// The Mac's Quit closed the sheets: the question is not put again unless the system refuses the quit.
    var quitting = false
    /// A setup was under way in this stretch of use (since the app last came to the front): nothing is
    /// asked or told until the next one.
    var setupThisStretch = false
}

/// What the owner did in the app, from a fixed list: the usage statistics count these and never what
/// they were done with.
public enum UsageSignal: Sendable, Equatable {
    case launchStarted, firstScreenShown
    case screen(Tab)
    case mailSent, searchSubmitted, eventCreated, contactCreated
    /// A pairing ended on this side, as `UsagePairing` tells it.
    case devicePaired(UsagePairing)
}

/// How a pairing ended on this side, from fixed lists: never a device's name, an address, an account
/// or a code.
public struct UsagePairing: Sendable, Equatable {
    public enum Side: String, Sendable { case sent, received }
    /// `listed`: the device brought in is among those kept in step (on the sending side: the setup was brought in);
    /// `notListed`: its reads ended without that; `stopped`: the pairing ended early, a wrong code
    /// among the reasons; `failed`: anything else.
    public enum Outcome: String, Sendable { case listed, notListed, stopped, failed }
    /// How the account the setup is kept on got its sign-in on the receiving side.
    public enum SignIn: String, Sendable { case copied, deviceGrant, deviceGrantFallback, none }

    public var side: Side
    public var outcome: Outcome
    /// The setup was kept in step (on the receiving side: the pairing listed this device).
    public var kept: Bool
    /// The receiving side's sign-in; nil on the sending side.
    public var signIn: SignIn?

    public init(side: Side, outcome: Outcome, kept: Bool, signIn: SignIn? = nil) {
        self.side = side
        self.outcome = outcome
        self.kept = kept
        self.signIn = signIn
    }
}

/// What a build's usage statistics are fed from what the app sees, joined at app start
/// (`Modules.usage`): the build's statistics, which its engine holds and sends. The shared code
/// feeds it and never names the module.
@MainActor public protocol UsageFeed: AnyObject {
    /// The app came to the front, or left it.
    func foreground(_ active: Bool)
    /// An account's mail was brought in step (the engine's sync told `synced`): the earliest the
    /// owner has seen the app work.
    func mailRefreshed()
    /// What the owner did.
    func record(_ signal: UsageSignal)
}

extension UsageFeed {
    public func record(_ signal: UsageSignal) {}
}

/// Usage statistics and What's new: what the app feeds the build's usage module, the consent
/// question, and the release notes shown once a version. `AppModel.usage`.
@Observable @MainActor
public final class UsageModel: AppDomain {
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored let view = UsageViewState()
    public internal(set) var whatsNew: WhatsNewScreen?  // On screen; see `UsageModel+WhatsNew`.
    @ObservationIgnored public var whatsNewState = WhatsNewState()
    /// A module's launch screen on screen; see `UsageModel+LaunchPrompt`.
    public internal(set) var launchPrompt: LaunchPromptSheet?
    @ObservationIgnored var launchPromptState = LaunchPromptState()

    init() {}
}

extension UsageModel {
    func foreground(_ active: Bool) {
        guard view.active != active else { return }
        view.active = active
        app?.modules.usage?.foreground(active)
        if active {
            cameToFront()
            if !view.didLaunch {
                view.didLaunch = true
                signal(.launchStarted)
            }
            if view.rootVisible { rootShown() }
        }
    }

    /// A mail sync ended well.
    func mailRefreshed() {
        app?.modules.usage?.mailRefreshed()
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

    /// Something is being set up: the first run, an account, a pairing, a restore, a vault, a sign-in.
    var setupUnderWay: Bool {
        guard let app else { return false }
        let setup = app.setup
        return app.isAddingAccount || setup.firstRunHeld || !setup.openSetupScreens.isEmpty
            || app.firstRunRestore != nil || !app.signingIn.isEmpty || !setup.signingInProviders.isEmpty
            || setup.isBringingSetup || setup.setupFileToOpen != nil || setup.pendingSetupFile != nil
            || upgradeUnderWay
    }

    /// The app came to the front: a setup that has ended holds nothing back any more. Also told by the
    /// Mac, where leaving for another app sends the app to no background.
    func cameToFront() {
        if !setupUnderWay { view.setupThisStretch = false }
    }

    /// A setup began: see `ViewState.setupThisStretch`.
    func setupBegan() {
        if !view.setupThisStretch { view.setupThisStretch = true }
    }

    /// Nothing is being set up, nor was since the app came to the front.
    var isPastSetup: Bool { !setupUnderWay && !view.setupThisStretch }

    var canPresentConsent: Bool {
        guard let app else { return false }
        return view.active && view.rootVisible && !view.quitting && !app.isPresenting && !app.isDrawerOpen
            && isPastSetup && app.signInFailure == nil && app.modules.usagePresentation?.needsConsent == true
    }

    /// Only the owner's own dismissal is a decline. A sheet the app takes down (backgrounding, a sign-in
    /// or a sheet that opens) is shown again once the app can present it.
    func consentDismissed() {
        guard canPresentConsent, let app, app.modules.usagePresentation?.needsConsent == true else { return }
        app.modules.usagePresentation?.declined()
    }
}
