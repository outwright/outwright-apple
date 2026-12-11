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
    /// Decided for this run: shown, or passed over and recorded.
    var done = false
    /// The notes, read once.
    var notes: ReleaseNotes?
    var unreadable = false
}

extension UsageModel {
    /// The notes file this app carries: the Mac's, or the iPhone and iPad's.
    private var whatsNewFile: NotesFile { app?.capabilities.windows == true ? .mac : .ios }

    /// What's new may go up now: the root is on screen and nothing else is put to the owner (the
    /// first-run screens, Add account and its account-added screen, an upgrade's handover, sign-in,
    /// another sheet); the usage question goes first.
    var canPresentWhatsNew: Bool {
        guard let app else { return false }
        return view.rootVisible && !view.quitting && !app.isPresenting && !app.isDrawerOpen && app.signingIn.isEmpty
            && app.signInFailure == nil && !app.isAddingAccount && !upgradeUnderWay
            && app.modules.usagePresentation?.needsConsent != true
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
        guard let app, whatsNewState.enabled, !whatsNewState.done, whatsNew == nil, app.engineAccountsRead else {
            return
        }
        let running = whatsNewState.running
        guard canPresentWhatsNew, NotesVersion(running) != nil else { return }
        guard let notes = whatsNewReadNotes() else {
            record(running)
            return
        }
        let decided = WhatsNewDecision.decide(
            notes: notes,
            WhatsNewSituation(
                lastSeen: whatsNewState.defaults.string(forKey: SettingsKeys.whatsNewSeen),
                running: running, hasAccounts: !app.engineAccounts.isEmpty))
        if decided.record { record(running) }
        if let screen = decided.screen {
            whatsNewState.done = true
            whatsNew = screen
        }
    }

    /// Keeps the running build's version as seen: a release's X.Y.Z, or a local build's whole version.
    private func record(_ running: String) {
        whatsNewState.done = true
        whatsNewState.defaults.set(running, forKey: SettingsKeys.whatsNewSeen)
    }

    /// The owner closed What's new.
    public func whatsNewDismissed() {
        whatsNew = nil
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
