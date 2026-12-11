// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightUI

/// The Mac app's Quit, apart from AppKit (`MacAppDelegate` gives it AppKit's): the owner is asked
/// about an editor's unsaved work, every sheet closes and what is pending is committed, for
/// `patience` at most (a message open in compose is waited for until it is kept, its window on
/// screen, for `draftPatience` at most, or stops the Quit when it cannot be kept or is not kept in
/// that time, once: the next Quit quits); then the app
/// terminates. Each quit request is answered once, by its own commit, its own timer or the owner's
/// Cancel, and so is every quit event held for it.
@MainActor
final class MacQuit {
    /// What Quit needs of the system.
    struct System {
        /// Asks the app to terminate; returning means the system refused.
        var terminate: @MainActor () -> Void
        /// Whether a window of the app has a sheet open.
        var sheetOpen: @MainActor () -> Bool
        /// Save, Don't Save or Cancel, asked of the owner.
        var askAboutUnsavedWork: @MainActor () -> UnsavedChoice
        /// Answers the held quit event: the app quits, or the quit was cancelled.
        var answer: @MainActor (_ event: Int, _ quits: Bool) -> Void
        /// Takes the app's windows off screen, the app staying the active one.
        var hideWindows: @MainActor () -> Void
        /// Puts them back, when Quit was abandoned.
        var showWindows: @MainActor () -> Void
        /// Whether the Q of ⌘Q is still held down.
        var quitKeyDown: @MainActor () -> Bool
    }

    /// The model whose sheets close and whose pending changes are committed at Quit.
    var model: AppModel?
    private let system: System
    /// The longest Quit waits for the commit.
    private let patience: Duration
    /// The longest Quit waits for a message open in compose to be kept.
    private let draftPatience: Duration
    /// How many times Quit looks for the sheets to have gone, `sheetPause` apart.
    private let sheetWaits: Int
    private let sheetPause: Duration
    /// How many times Quit looks for a held ⌘Q to be let go before terminating, `keyPause` apart.
    private let keyWaits: Int
    private let keyPause: Duration
    /// How Quit waits out its pauses and its patience: `Task.sleep`, or a test's.
    private let sleep: @Sendable (Duration) async throws -> Void
    /// The windows are off screen for a Quit under way.
    private var hidden = false
    private var requests = QuitRequests()
    /// The owner is being asked about unsaved work: a quit meanwhile is decided by that answer.
    private var deciding = false
    /// A Quit stayed over a message that could not be kept, its window saying why, or that was not
    /// kept within `draftPatience`: the next one quits whether it is kept or not. A Quit that went on
    /// over it, and a keep that worked, forget it.
    private var draftRefused = false
    /// The request whose commit (keeping the drafts) is still under way.
    private var committing: Int?
    /// The uninstaller's Quit: nothing is asked or waited for.
    private var whateverIsOpen = false

    init(
        system: System, patience: Duration = .seconds(5), draftPatience: Duration = .seconds(30),
        sheetWaits: Int = 40, sheetPause: Duration = .milliseconds(50), keyWaits: Int = 40,
        keyPause: Duration = .milliseconds(25),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.system = system
        self.patience = patience
        self.draftPatience = draftPatience
        self.sheetWaits = sheetWaits
        self.sheetPause = sheetPause
        self.keyWaits = keyWaits
        self.keyPause = keyPause
        self.sleep = sleep
    }

    /// Whether a Quit's commit (keeping the drafts) is still under way, answered or not.
    var isCommitting: Bool { committing != nil }

    /// Quit, asked by the menu or by the quit event numbered `event`; `whateverIsOpen` (the
    /// uninstaller's, the daemon gone) asks nothing and quits whether what is open is kept or not.
    func quit(event: Int? = nil, whateverIsOpen: Bool = false) {
        if whateverIsOpen { self.whateverIsOpen = true }
        guard let model else {
            if let event { system.answer(event, true) }
            system.terminate()
            return
        }
        if deciding {
            if let event { requests.join(event: event) }
            return
        }
        let request = requests.begin(event: event)
        guard model.unsavedEditorCount > 0, !self.whateverIsOpen else {
            commit(request, model)
            return
        }
        deciding = true
        Task { @MainActor in
            let choice = system.askAboutUnsavedWork()
            let goesOn = await model.resolveUnsaved(choice)
            deciding = false
            if goesOn { commit(request, model) } else { finish(request, staying: true) }
        }
    }

    /// Asked to terminate (by Quit once ready, or by anything else): true when ready, else Quit
    /// starts, which asks again.
    func shouldTerminate() -> Bool {
        if requests.isReady || model == nil { return true }
        quit()
        return false
    }

    /// The windows off screen at once, so Quit shows while it works (the app stays the active one, so a
    /// second ⌘Q is still its own), the sheets closed and what is pending committed, then the request
    /// is answered; its timer answers it if the commit takes too long. While a message being written
    /// is kept the windows stay, so the app never sits with nothing on screen waiting for it.
    private func commit(_ request: Int, _ model: AppModel) {
        let quitsAnyway = draftRefused || whateverIsOpen
        // This Quit goes on over a draft not kept: the next one waits for its draft again.
        draftRefused = false
        if !hidden, quitsAnyway || !model.hasOpenDrafts {
            hidden = true
            system.hideWindows()
        }
        model.closeSheetsForQuit()
        committing = request
        Task { @MainActor in
            let kept = await model.prepareToQuit()
            if committing == request { committing = nil }
            for _ in 0 ..< sheetWaits where system.sheetOpen() {
                try? await sleep(sheetPause)
            }
            // A message that could not be kept stays, its window saying why; the next Quit quits. One
            // kept is forgotten, however late.
            draftRefused = !kept && !quitsAnyway
            finish(request, staying: !kept && !quitsAnyway)
        }
        Task { @MainActor in
            try? await sleep(patience)
            // A message being written is waited for while it is kept, up to `draftPatience`; unless
            // Quit goes on whatever is open.
            guard !quitsAnyway, model.hasOpenDrafts else {
                finish(request)
                return
            }
            if draftPatience > patience { try? await sleep(draftPatience - patience) }
            guard committing == request else { return }
            // Still being kept: Quit stays, the message's window showing it is kept; the next Quit quits.
            draftRefused = true
            finish(request, staying: true)
        }
    }

    /// The request's commit, its timer or the owner's Cancel, whichever comes first: the quit events
    /// held are answered, then the app terminates, or stays when it was cancelled or a sheet is still
    /// open. A terminate that returns was refused: the next Quit commits again before it terminates.
    private func finish(_ request: Int, staying: Bool = false) {
        let sheetOpen = system.sheetOpen()
        guard let decided = requests.answer(request, staying: staying || sheetOpen) else { return }
        for event in decided.events { system.answer(event, decided.quits) }
        guard decided.quits else {
            showWindowsAgain()
            model?.quitAbandoned()
            return
        }
        Task { @MainActor in
            // A ⌘Q still held is waited out, so its repeats never reach the app that comes in front.
            for _ in 0 ..< keyWaits where system.quitKeyDown() {
                try? await sleep(keyPause)
            }
            system.terminate()
            requests.terminateRefused()
            showWindowsAgain()
            model?.quitAbandoned()
        }
    }

    private func showWindowsAgain() {
        guard hidden else { return }
        hidden = false
        system.showWindows()
    }
}
