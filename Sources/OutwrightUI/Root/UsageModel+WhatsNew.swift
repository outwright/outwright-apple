// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightClient

/// What the app keeps for What's new: where and what it reads, and what this run has learnt.
public struct WhatsNewState {
    /// Where the version last seen is kept.
    var defaults: UserDefaults = .standard
    /// Off in a test build that hooks it off (`LaunchHooks.showsWhatsNew`).
    public var enabled = true
    /// The running version, as the notes compare it.
    var running = EngineBuild.version
    /// The notes the app carries, read from its platform's file; nil reads the bundle.
    var read: (() throws(ReleaseNotesError) -> ReleaseNotes)?
    /// Whether this is a first installation was looked at, and was: nothing is new to it.
    var installChecked = false
    var firstInstall = false
    /// Decided for this run: shown, or passed over and recorded.
    var done = false
    /// Decided at least once this run, whatever it decided: the launch screens come after.
    var decided = false
    /// The notes, read once.
    var notes: ReleaseNotes?
    var unreadable = false
}

extension UsageModel {
    /// The notes file this app carries: the Mac's, or the iPhone and iPad's.
    private var whatsNewFile: NotesFile { app?.capabilities.windows == true ? .mac : .ios }

    /// What's new may go up now: the root is on screen, nothing is being set up nor was since the app
    /// came to the front (`isPastSetup`), and nothing else is put to the owner; the usage question goes
    /// first.
    var canPresentWhatsNew: Bool {
        guard let app else { return false }
        return view.rootVisible && !view.quitting && !app.isPresenting && !app.isDrawerOpen && isPastSetup
            && app.signInFailure == nil && app.modules.usagePresentation?.needsConsent != true
    }

    /// The notes, read once a run; nil when the app carries none it can read.
    private func whatsNewReadNotes() -> ReleaseNotes? {
        if let notes = whatsNewState.notes { return notes }
        guard !whatsNewState.unreadable else { return nil }
        do {
            let notes = try whatsNewState.read?() ?? ReleaseNotes.bundled(whatsNewFile)
            whatsNewState.notes = notes
            return notes
        } catch {
            whatsNewState.unreadable = true
            return nil
        }
    }

    /// Shows What's new when this run has something for the owner and may put it up: called as the
    /// accounts and what is on screen change. Decides once a run; a new owner without an account
    /// waits for the first one.
    public func considerWhatsNew() {
        // What's new records this launch's version: the launch screens decide by the one before.
        captureLaunchLastSeen()
        noteFirstInstall()
        defer { considerLaunchPrompt() }
        guard let app, whatsNewState.enabled, !whatsNewState.done, whatsNew == nil, app.engineAccountsRead else {
            return
        }
        let running = whatsNewState.running
        guard canPresentWhatsNew, NotesVersion(running) != nil else { return }
        settleLaunchPrompts()
        whatsNewState.decided = true
        guard !whatsNewState.firstInstall, let notes = whatsNewReadNotes() else {
            record(running)
            return
        }
        let decided = WhatsNewDecision.decide(
            notes: notes,
            WhatsNewSituation(
                lastSeen: whatsNewState.defaults.string(forKey: SettingsKeys.whatsNewSeen),
                running: running, hasAccounts: !app.heldAccounts.isEmpty))
        if decided.record { record(running) }
        if let screen = decided.screen {
            whatsNewState.done = true
            whatsNew = screen
        }
    }

    /// As the accounts are first read, no version seen and no account is a first installation: the
    /// running version is kept as seen at once, so no later run takes it for an upgrade.
    private func noteFirstInstall() {
        guard let app, whatsNewState.enabled, !whatsNewState.installChecked, app.engineAccountsRead,
            !upgradeUnderWay
        else { return }
        whatsNewState.installChecked = true
        let running = whatsNewState.running
        guard launchLastSeen == nil, app.heldAccounts.isEmpty, NotesVersion(running) != nil else { return }
        whatsNewState.firstInstall = true
        whatsNewState.defaults.set(running, forKey: SettingsKeys.whatsNewSeen)
    }

    /// Keeps the running build's version as seen: a release's X.Y.Z, or a local build's whole version.
    private func record(_ running: String) {
        whatsNewState.done = true
        whatsNewState.defaults.set(running, forKey: SettingsKeys.whatsNewSeen)
    }

    /// The owner closed What's new.
    public func whatsNewDismissed() {
        whatsNew = nil
        considerLaunchPrompt()
    }

    /// What's new as launch shows it, for Settings and the Help menu: in a local build what is
    /// unreleased, then the latest release.
    var whatsNewLatest: WhatsNewScreen? {
        guard let notes = whatsNewReadNotes() else { return nil }
        return WhatsNewDecision.current(notes: notes, running: whatsNewState.running)
    }

    /// There are notes to show again.
    public var hasWhatsNew: Bool { whatsNewLatest != nil }

    /// The latest notes can go up now: nothing else is in front (the Mac's Help menu).
    public var canShowWhatsNewAgain: Bool { app?.isPresenting == false && hasWhatsNew }

    /// Shows the latest notes again; nothing is recorded.
    public func showWhatsNew() {
        guard let latest = whatsNewLatest else { return }
        whatsNew = latest
    }
}
