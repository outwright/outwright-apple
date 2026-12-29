// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import AppKit
import Foundation
import OutwrightClient
public import OutwrightUI
public import SwiftUI

/// What the Mac app does as it quits: the owner is asked about an editor's unsaved work (Save, Don't
/// Save, Cancel), every sheet closes (an app with a sheet open is not quit, and its delegate is never
/// asked), and the move or delete still in its undo window reaches the daemon
/// (`AppModel.prepareToQuit`), for a few seconds at most; then the app terminates. The daemon runs on.
///
/// This happens before the app is asked to terminate, not in answer to it: while an answer is
/// outstanding (`terminateLater`) AppKit runs only its modal run loop, where no task of the app's
/// runs, so the answer would never come. A quit event (a log out, a restart, the Dock) is held
/// instead, and answered only once the app has decided: yes once what is pending is committed, no
/// when the owner cancels or a sheet stays open, so a log out waits for the app and never hangs on it.
public final class MacAppDelegate: NSObject, NSApplicationDelegate {
    /// The model whose sheets close and whose pending changes are committed at Quit.
    @MainActor public static var model: AppModel? {
        get { quitter.model }
        set {
            quitter.model = newValue
            if newValue != nil, let link = pendingLink {
                pendingLink = nil
                open(link)
            }
        }
    }
    /// Quit, on AppKit.
    @MainActor private static let quitter = MacQuit(system: MacQuit.System(
        terminate: { NSApp.terminate(nil) },
        sheetOpen: { NSApp.windows.contains { $0.attachedSheet != nil } },
        askAboutUnsavedWork: askAboutUnsavedWork,
        answer: answer,
        hideWindows: {
            hiddenForQuit = NSApp.windows.filter(\.isVisible)
            for window in hiddenForQuit { window.orderOut(nil) }
        },
        showWindows: {
            // Quit denied every confirm, so their panel stays away.
            for window in hiddenForQuit where !(window is ConfirmPanel) { window.orderFront(nil) }
            hiddenForQuit = []
        },
        quitKeyDown: { CGEventSource.keyState(.combinedSessionState, key: quitKey) }))
    /// The windows Quit took off screen, to be put back if it is abandoned.
    @MainActor private static var hiddenForQuit: [NSWindow] = []
    /// The Q key (kVK_ANSI_Q).
    private static let quitKey: CGKeyCode = 0x0C
    /// The quit events held for their answer, by the number `quitter` knows them by.
    @MainActor private static var heldEvents: [Int: NSAppleEventManager.SuspensionID] = [:]
    @MainActor private static var lastEvent = 0
    /// A way to open the app's windows, from whichever window last appeared (`MacWindowOpener`).
    @MainActor public static var openWindow: OpenWindowAction?

    override public init() {
        super.init()
    }

    @MainActor
    public func applicationWillFinishLaunching(_ notification: Notification) {
        // Set before launch ends, so the link that launched the app (a click on one of the daemon's
        // notices) is delivered.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(linkEvent(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    /// A link opened on the app (`MacLink`): one of its own, as the daemon opens one when its notice
    /// is clicked, or a mailto link another app opened.
    @MainActor @objc
    private func linkEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
            let url = URL(string: text), let link = MacLink(url: url)
        else { return }
        Self.open(link)
    }

    /// A link that came before the model was made, opened once it is (`model`).
    @MainActor private static var pendingLink: MacLink?

    @MainActor
    public func applicationDidFinishLaunching(_ notification: Notification) {
        // What an earlier run left (attachment copies Quick Look showed), removed in the background.
        LaunchCleanup.start()
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(quitEvent(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
    }

    /// The quit event (the Dock's Quit, a log out, a restart): as the menu's Quit, the event held
    /// until the app has decided.
    @MainActor @objc
    private func quitEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let suspension = NSAppleEventManager.shared().suspendCurrentAppleEvent() else {
            Self.quit()
            return
        }
        Self.lastEvent &+= 1
        Self.heldEvents[Self.lastEvent] = suspension
        Self.quit(event: Self.lastEvent)
    }

    /// Quit: unsaved work asked about, the sheets closed and what is pending committed, then the app
    /// terminates; `whateverIsOpen` (the uninstaller's, the daemon gone) asks nothing and waits for
    /// nothing to be kept.
    @MainActor
    public static func quit(event: Int? = nil, whateverIsOpen: Bool = false) {
        quitter.quit(event: event, whateverIsOpen: whateverIsOpen)
    }

    /// Keeps what is open in the app (messages being written, changes waiting) as Quit does, the app
    /// staying: false when a message could not be kept, its window saying why.
    @MainActor
    public static func keepOpenWork() async -> Bool {
        await quitter.model?.prepareToQuit() ?? true
    }

    /// Answers a held quit event: done, or cancelled by the user (userCanceledErr), which keeps a log
    /// out or a restart from going on.
    @MainActor
    private static func answer(_ event: Int, quits: Bool) {
        guard let suspension = heldEvents.removeValue(forKey: event) else { return }
        let manager = NSAppleEventManager.shared()
        if !quits {
            manager.replyAppleEvent(forSuspensionID: suspension)
                .setParam(NSAppleEventDescriptor(int32: Int32(userCanceledErr)), forKeyword: keyErrorNumber)
        }
        manager.resume(withSuspensionID: suspension)
    }

    /// Save, Don't Save or Cancel, as Mac apps ask at Quit; Return saves, Escape cancels and Command-D
    /// does not save. Asked in an alert of the app's own before anything closes, so Quit goes on once
    /// it is answered.
    @MainActor
    private static func askAboutUnsavedWork() -> UnsavedChoice {
        NSApplication.shared.activate()
        let alert = NSAlert()
        alert.messageText = String(localized: "Do you want to save the changes you made?", bundle: .module)
        alert.informativeText = String(localized: "Your changes will be lost if you don't save them.", bundle: .module)
        alert.addButton(withTitle: String(localized: "Save", bundle: .module))
        let dontSave = alert.addButton(withTitle: String(localized: "Don't Save", bundle: .module))
        dontSave.keyEquivalent = "d"
        dontSave.keyEquivalentModifierMask = [.command]
        let cancel = alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        cancel.keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }

    /// Asked to terminate (by Quit once ready, or by anything else): terminates when ready, else
    /// quits as Quit does, which asks again.
    @MainActor
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.quitter.shouldTerminate() ? .terminateNow : .terminateCancel
    }

    /// Quitting: what a setup copied (a passphrase) and has not yet expired leaves the clipboard
    /// with the app.
    @MainActor
    public func applicationWillTerminate(_ notification: Notification) {
        clearSetupClipboard()
    }
}

/// A clicked notice of the daemon's opens the app on what it names (`MacLink`): a message in a
/// window of its own, the summary of many its account's Inbox in the main window
/// (`AppModel.showMessage`), a reminder its event; the app comes to the front.
extension MacAppDelegate {
    /// Whether `request` opens the main window too: the summary of many (its account's Inbox), or a
    /// message when no window of the app is on screen to show it beside.
    nonisolated static func opensMainWindow(for request: MessageRequest, anyWindowVisible: Bool) -> Bool {
        request.message == nil || !anyWindowVisible
    }

    @MainActor
    static func open(_ link: MacLink) {
        NSApplication.shared.activate()
        guard let model else {
            pendingLink = link
            return
        }
        let anyWindowVisible = NSApp.windows.contains(where: \.isVisible)
        switch link {
        case .message(let request):
            open(request, in: model, anyWindowVisible: anyWindowVisible) { openWindow?(id: "main") }
        case .event(let request):
            if !anyWindowVisible { openWindow?(id: "main") }
            model.showEvent(request)
        case .compose(let link):
            // Its window is opened here: the app may have no window open to open it.
            MacMenu.mailto(link, model) { openWindow?(id: $0, value: $1) }
        }
    }

    /// Shows `request` in `model`, opening the main window first (`openMain`) when it goes there.
    @MainActor
    static func open(
        _ request: MessageRequest, in model: AppModel, anyWindowVisible: Bool, openMain: () -> Void
    ) {
        if opensMainWindow(for: request, anyWindowVisible: anyWindowVisible) { openMain() }
        model.showMessage(request)
    }
}
