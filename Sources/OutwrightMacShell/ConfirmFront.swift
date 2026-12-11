// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AppKit
import OutwrightUI
import SwiftUI

/// What the screen does with a confirm: AppKit in the app, a fake in the tests.
@MainActor
protocol ConfirmScreen: AnyObject {
    /// Shows `confirms` in front of every app's windows, focused, without making the app active.
    func present(_ confirms: OwnerConfirms)
    /// Takes the confirm off the screen.
    func dismiss()
    /// Bounces the Dock icon until the app is active or the request is cancelled.
    func requestAttention() -> Int
    func cancelAttention(_ request: Int)
}

/// Brings each confirm in front of whatever app the owner is in, focused, and leaves that app the
/// active one: the owner answers and goes on where they were. Since macOS 14 a background app is
/// activated only when the frontmost app yields, and an ordinary window of an inactive app can be
/// neither focused nor clicked without activating it, so the confirm is a non-activating panel.
/// The Dock icon asks for attention until the confirms are settled.
@MainActor
final class ConfirmFront {
    static let shared = ConfirmFront(screen: AppKitConfirmScreen())

    private let screen: any ConfirmScreen
    private var attention: Int?
    /// The confirm on screen, so one shown again (a window of the app appearing) is left as it is.
    private var shown: String?

    init(screen: any ConfirmScreen) {
        self.screen = screen
        (screen as? AppKitConfirmScreen)?.front = self
    }

    /// The confirm of `confirms` is to be shown: a new one comes in front, focused, and the Dock icon
    /// asks again (the owner may have stopped the last request by clicking it).
    func show(_ confirms: OwnerConfirms) {
        guard let id = confirms.current?.id, id != shown else { return }
        shown = id
        screen.present(confirms)
        if let request = attention { screen.cancelAttention(request) }
        attention = screen.requestAttention()
    }

    /// No confirm of `confirms` is left: the panel goes and the Dock icon stops asking.
    func settled(_ confirms: OwnerConfirms) {
        guard confirms.current == nil else { return }
        shown = nil
        screen.dismiss()
        guard let request = attention else { return }
        attention = nil
        screen.cancelAttention(request)
    }

    /// The owner closed the panel: the confirm it shows is a no, and the next waiting one is shown.
    func closeAsked(_ confirms: OwnerConfirms) {
        if let id = confirms.current?.id { confirms.windowClosed(id) }
    }
}

/// The AppKit side: one panel, made for the first confirm and kept, showing the confirm view.
@MainActor
final class AppKitConfirmScreen: NSObject, ConfirmScreen, NSWindowDelegate {
    weak var front: ConfirmFront?
    private var panel: ConfirmPanel?
    private weak var confirms: OwnerConfirms?

    func present(_ confirms: OwnerConfirms) {
        let panel = panel(for: confirms)
        // The report differs per confirm, so the panel is measured each time it is shown.
        panel.contentView?.layoutSubtreeIfNeeded()
        if let size = panel.contentView?.fittingSize { panel.setContentSize(size) }
        if !panel.isVisible { panel.center() }
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func dismiss() {
        panel?.orderOut(nil)
    }

    func requestAttention() -> Int {
        NSApplication.shared.requestUserAttention(.criticalRequest)
    }

    func cancelAttention(_ request: Int) {
        NSApplication.shared.cancelUserAttentionRequest(request)
    }

    /// The close button: the confirm is denied, and the panel stays for the next one (`settled`
    /// takes it away when none is left).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let confirms { front?.closeAsked(confirms) }
        return false
    }

    private func panel(for confirms: OwnerConfirms) -> ConfirmPanel {
        if let panel, self.confirms === confirms { return panel }
        let panel = self.panel ?? ConfirmPanel()
        panel.contentView = NSHostingView(rootView: OwnerConfirmView(confirms: confirms))
        panel.delegate = self
        self.panel = panel
        self.confirms = confirms
        return panel
    }
}

/// A floating panel that takes focus and clicks without making the app active, on the Space the
/// owner is on (also beside a full-screen app).
final class ConfirmPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 160),
            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        title = String(localized: "Confirm", bundle: .module)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
    }

    override var canBecomeKey: Bool { true }
}
