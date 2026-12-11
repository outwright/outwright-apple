// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI

#if os(macOS)
import AppKit

/// The Mac's reading pane takes the scrolling keys once the owner clicks in it, wherever (the body,
/// a header, the space around them), as Outlook's does, until the focus moves elsewhere. It watches
/// the window's clicks and keys rather than taking the focus, so selecting and copying text in the
/// pane works as before. An HTML body handles its own keys (`LockedPageView`).
@MainActor final class PaneKeys {
    /// The pane, whose area a click must land in.
    weak var region: NSView?
    /// The pane's scroll view: the one the keys move.
    weak var scroll: NSScrollView?
    /// What had the focus just after the last click in the pane; the keys are the pane's while it
    /// still has.
    private weak var focusAfterClick: NSResponder?
    /// What had the focus after the click was a view (which a rebuild may take away and free), not
    /// the window.
    private var focusWasView = false
    private var clicked = false
    /// The window's event monitor while the pane is on screen; read again only to remove it.
    private nonisolated(unsafe) var monitor: Any?

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    /// Starts watching `region`'s window, as the pane comes on screen; once at a time.
    func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            let taken = MainActor.assumeIsolated { self.takes(event) }
            return taken ? nil : event
        }
    }

    /// Moves the pane's scroll view down by `distance`, as far as it goes, once what changed is laid
    /// out (so the end it stops at is the new one).
    func move(by distance: CGFloat) {
        guard distance > 0 else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.moveNow(by: distance) }
        }
    }

    private func moveNow(by distance: CGFloat) {
        guard let scroll, let total = scroll.documentView?.frame.height else { return }
        let clip = scroll.contentView
        let last = max(total + clip.contentInsets.bottom - clip.bounds.height, -clip.contentInsets.top)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(clip.bounds.origin.y + distance, last)))
        scroll.reflectScrolledClipView(clip)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Whether the pane takes `event` (a scrolling key, once clicked in); a click only marks it.
    private func takes(_ event: NSEvent) -> Bool {
        guard let region, let window = region.window, event.window === window else { return false }
        if event.type == .leftMouseDown {
            clicked = region.bounds.contains(region.convert(event.locationInWindow, from: nil))
            focusAfterClick = nil
            focusWasView = false
            if clicked {
                let before = window.firstResponder.flatMap(Self.field)
                // A click in the visible part of the field that has the focus (the caret moved, a word
                // selected) is the field's; one on what lies over a part scrolled away is not.
                let inField = (before as? NSView).map {
                    $0.window === window
                        && $0.convert($0.bounds.intersection($0.visibleRect), to: nil).contains(event.locationInWindow)
                } ?? false
                Task { @MainActor [weak self, weak window] in
                    guard let window else { return }
                    // A field that had the focus before a click elsewhere in the pane and still has it
                    // (the search field) gives it up, as to any place that reads rather than types; a
                    // field the click went into (an invitation's comment) keeps it.
                    if !inField, let before, let after = window.firstResponder.flatMap(Self.field), before === after {
                        window.makeFirstResponder(nil)
                    }
                    self?.focusAfterClick = window.firstResponder
                    self?.focusWasView = window.firstResponder is NSView
                }
            }
            return false
        }
        guard clicked, let responder = window.firstResponder else { return false }
        if responder !== focusAfterClick {
            let gone = focusWasView && (focusAfterClick == nil || (focusAfterClick as? NSView)?.window == nil)
            if responder === window, gone {
                // What had the focus went away (the message's page made anew), the owner did not
                // move it: the keys stay the pane's.
                focusAfterClick = responder
                focusWasView = false
            } else {
                // The focus moved on since the click (Tab, Escape): the keys are no longer the pane's
                // until it is clicked again.
                clicked = false
                return false
            }
        }
        guard
            !(responder is LockedPageView), !Self.types(responder),
            let key = PaneScrollKey(keyCode: event.keyCode, modifiers: event.modifierFlags),
            let scroll
        else { return false }
        key.scroll(scroll)
        return true
    }

    /// Whether `responder` takes typing (a field), which keeps its keys.
    private static func types(_ responder: NSResponder) -> Bool {
        field(responder) != nil
    }

    /// The field `responder` types into: a text view that takes typing, or the text field the
    /// window's shared field editor is editing for.
    private static func field(_ responder: NSResponder) -> NSObject? {
        if let text = responder as? NSTextView {
            if text.isFieldEditor { return (text.delegate as? NSObject) ?? text }
            return text.isEditable ? text : nil
        }
        return responder as? NSTextField
    }
}

/// Marks the pane's area for `PaneKeys`.
private struct PaneKeysRegion: NSViewRepresentable {
    let keys: PaneKeys

    func makeNSView(context: Context) -> NSView {
        let view = PassThroughView()
        keys.region = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// Marks the pane's scroll view for `PaneKeys`: put inside the scroll view's content.
private struct PaneKeysTarget: NSViewRepresentable {
    let keys: PaneKeys

    func makeNSView(context: Context) -> NSView {
        let view = PassThroughView()
        view.onWindow = { [weak keys, weak view] in keys?.scroll = view?.enclosingScrollView }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// A view that takes no clicks and says when it joins a window.
private final class PassThroughView: NSView {
    var onWindow: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?()
    }
}

extension View {
    /// This view is the Mac's reading pane whose scrolling keys `keys` handles.
    func paneKeysRegion(_ keys: PaneKeys) -> some View {
        background(PaneKeysRegion(keys: keys))
            .onAppear { keys.watch() }
            .onDisappear { keys.stop() }
    }

    /// This view is the content of the pane's scroll view.
    func paneKeysTarget(_ keys: PaneKeys) -> some View {
        background(PaneKeysTarget(keys: keys))
    }
}
#else
/// The phone and iPad have no keys to scroll the reading pane with, and hold no header.
@MainActor final class PaneKeys {
    func move(by distance: CGFloat) {}
}

extension View {
    func paneKeysRegion(_ keys: PaneKeys) -> some View { self }
    func paneKeysTarget(_ keys: PaneKeys) -> some View { self }
}
#endif
