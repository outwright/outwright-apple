// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI
import WebKit

#if os(iOS)
import UIKit.UIGestureRecognizerSubclass
#endif

/// The compose editor: the owner's part, as HTML, written in a locked web view (`EditorController`).
/// It reports to `events` and hands the compose model the editor to drive (`attach`).
@MainActor struct WebEditor {
    /// The body it starts with.
    let html: String
    /// Remote pictures show (the start's sender is allowed, or the message is the owner's own).
    let allowRemote: Bool
    /// The pictures its HTML shows by `cid:`, by their normalised content id.
    let pictures: [String: CIDPicture]
    let events: any ComposeEditorEvents
    let attach: @MainActor (any ComposeEditing) -> Void
    /// The rule list couldn't be compiled, or the page kept ending: nothing is shown.
    let onUnavailable: @MainActor () -> Void
    /// A finger came down on the editor (iOS), before the web view acts on it.
    let onTouch: @MainActor () -> Void

    init(
        html: String, allowRemote: Bool, pictures: [String: CIDPicture], events: any ComposeEditorEvents,
        attach: @escaping @MainActor (any ComposeEditing) -> Void,
        onUnavailable: @escaping @MainActor () -> Void = {}, onTouch: @escaping @MainActor () -> Void = {}
    ) {
        self.html = html
        self.allowRemote = allowRemote
        self.pictures = pictures
        self.events = events
        self.attach = attach
        self.onUnavailable = onUnavailable
        self.onTouch = onTouch
    }

    func makeCoordinator() -> EditorController {
        EditorController(
            html: html, allowRemote: allowRemote, pictures: pictures, events: events, onUnavailable: onUnavailable)
    }

    private func make(_ controller: EditorController) -> EditorWebView {
        let webView = controller.makeWebView()
        attach(controller)
        return webView
    }
}

#if os(iOS)
extension WebEditor: UIViewRepresentable {
    func makeUIView(context: Context) -> EditorWebView {
        let webView = make(context.coordinator)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.addGestureRecognizer(TouchNotice(controller: context.coordinator, onTouch: onTouch))
        return webView
    }

    func updateUIView(_ webView: EditorWebView, context: Context) {
        context.coordinator.picturesCame(pictures)
        for notice in webView.gestureRecognizers ?? [] {
            (notice as? TouchNotice)?.onTouch = onTouch
        }
    }

    static func dismantleUIView(_ webView: EditorWebView, coordinator: EditorController) {
        coordinator.dismantle()
        Task { await ReadingConfiguration.forget() }
    }
}

/// Tells of a finger coming down on the editor and claims nothing: it fails at once, so the web
/// view's own gestures (the caret, selection, scrolling) go on as if it weren't there.
final class TouchNotice: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var controller: EditorController?
    var onTouch: @MainActor () -> Void

    init(controller: EditorController, onTouch: @escaping @MainActor () -> Void) {
        self.controller = controller
        self.onTouch = onTouch
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        controller?.touched()
        onTouch()
        state = .failed
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
#else
extension WebEditor: NSViewRepresentable {
    func makeNSView(context: Context) -> EditorWebView {
        make(context.coordinator)
    }

    func updateNSView(_ webView: EditorWebView, context: Context) {
        context.coordinator.picturesCame(pictures)
    }

    static func dismantleNSView(_ webView: EditorWebView, coordinator: EditorController) {
        coordinator.dismantle()
        Task { await ReadingConfiguration.forget() }
    }
}
#endif
