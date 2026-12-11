// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import os
import WebKit

/// Web views made ahead, one of each kind, whose WebKit process is already running. WebKit gives
/// every web view a process of its own (one store or one pool shares data, never a process), and
/// starting one takes seconds on a busy phone: so a message's body and the compose editor take the
/// spare, made with everything their pages share, instead of a new view that waits for its own.
/// A spare is used for one page only and never handed back.
@MainActor
final class SpareWebViews {
    static let shared = SpareWebViews()

    enum Kind: Hashable, Sendable {
        /// A message's body (`LockedWebView`).
        case reader
        /// The compose editor (`EditorController`).
        case editor
    }

    /// A spare: its view, and the handler that serves its `cid:` pictures, which its taker fills.
    struct Spare<View: WKWebView> {
        let view: View
        let cids: CIDSchemeHandler
    }

    private struct Making {
        let view: WKWebView
        let cids: CIDSchemeHandler
        let watch: SpareWatch
    }

    /// Spares whose own empty page has loaded: their process is up.
    private var ready: [Kind: Making] = [:]
    /// Spares still loading their empty page.
    private var making: [Kind: Making] = [:]
    /// Spares of each kind whose process ended since one last loaded: past `endsAllowed` none is
    /// made again until the next warm-up, so a process that keeps ending doesn't loop.
    private var ends: [Kind: Int] = [:]
    static let endsAllowed = 3

    /// Makes a spare of each kind: at the app's start, and each time it comes to the front (the
    /// system may have ended a spare's process while it was away).
    func warmUp() {
        ends = [:]
        prepare(.reader)
        prepare(.editor)
    }

    /// Makes a spare of `kind` unless one is ready or on its way. Its empty locked page loads once
    /// the rule list blocking everything is on and the store refuses cookies, as any page does.
    func prepare(_ kind: Kind) {
        guard ready[kind] == nil, making[kind] == nil else { return }
        let cids = CIDSchemeHandler(pictures: [:])
        let configuration = ReadingConfiguration.make(allowRemote: false, cidHandler: cids)
        let view = Self.view(kind, configuration)
        let watch = SpareWatch(
            onFinish: { [weak self, weak view] in
                guard let self, let view else { return }
                self.loaded(kind, view)
            },
            onEnd: { [weak self, weak view] in
                guard let self, let view else { return }
                self.drop(kind, view)
            })
        view.navigationDelegate = watch
        making[kind] = Making(view: view, cids: cids, watch: watch)
        ReadingRuleLists.list(allowRemote: false) { [weak self, weak view] list in
            guard let self, let view, self.making[kind]?.view === view else { return }
            guard let list else {
                self.making[kind] = nil
                return
            }
            view.configuration.userContentController.add(list)
            ReadingConfiguration.whenCookiesRefused { [weak self, weak view] in
                guard let self, let view, self.making[kind]?.view === view else { return }
                view.loadHTMLString(ReadingConfiguration.page(html: "", allowRemote: false), baseURL: nil)
            }
        }
    }

    /// The ready spare of `kind` as a `View`, or nil when none is ready; it is never handed out again.
    /// Either way the next is made, once the taker's view is set up, for the page after this one.
    func take<View: WKWebView>(_ kind: Kind, as type: View.Type) -> Spare<View>? {
        defer { Task { @MainActor [weak self] in self?.prepare(kind) } }
        guard let spare = ready[kind], let view = spare.view as? View else { return nil }
        ready[kind] = nil
        view.navigationDelegate = nil
        return Spare(view: view, cids: spare.cids)
    }

    /// A spare of `kind` is ready to be taken.
    func hasReady(_ kind: Kind) -> Bool {
        ready[kind] != nil
    }

    /// The ready spare's view of `kind`, left in place.
    func readyView(_ kind: Kind) -> WKWebView? {
        ready[kind]?.view
    }

    private func loaded(_ kind: Kind, _ view: WKWebView) {
        guard let spare = making[kind], spare.view === view else { return }
        making[kind] = nil
        ready[kind] = spare
        ends[kind] = 0
    }

    /// The spare's process ended (or its page failed) before it was taken: it goes, and another is
    /// made in its place, up to `endsAllowed` times in a row.
    private func drop(_ kind: Kind, _ view: WKWebView) {
        guard making[kind]?.view === view || ready[kind]?.view === view else { return }
        making[kind] = nil
        ready[kind] = nil
        view.navigationDelegate = nil
        let ended = (ends[kind] ?? 0) + 1
        ends[kind] = ended
        if ended < Self.endsAllowed { prepare(kind) }
    }

    /// A new view of the class `kind`'s taker uses.
    private static func view(_ kind: Kind, _ configuration: WKWebViewConfiguration) -> WKWebView {
        switch kind {
        case .editor:
            return EditorWebView(frame: .zero, configuration: configuration)
        case .reader:
            #if os(macOS)
            return LockedPageView(frame: .zero, configuration: configuration)
            #else
            return WKWebView(frame: .zero, configuration: configuration)
            #endif
        }
    }
}

/// The wait for a page, from its view made to its first load finished, as a signpost interval
/// ("page", category "pages") that Instruments shows, with whether the view was a spare.
@MainActor
struct PageWait {
    private static let signposter = OSSignposter(subsystem: logSubsystem, category: "pages")
    private var state: OSSignpostIntervalState?

    init(_ kind: SpareWebViews.Kind, spare: Bool) {
        let name = kind == .reader ? "reader" : "editor"
        let id = Self.signposter.makeSignpostID()
        state = Self.signposter.beginInterval(
            "page", id: id, "\(name, privacy: .public) spare=\(spare, privacy: .public)")
    }

    /// Ends the interval, once.
    mutating func end() {
        guard let state else { return }
        Self.signposter.endInterval("page", state)
        self.state = nil
    }
}

/// Watches a spare's own page: it loaded, or its process ended.
@MainActor
private final class SpareWatch: NSObject, WKNavigationDelegate {
    let onFinish: @MainActor () -> Void
    let onEnd: @MainActor () -> Void

    init(onFinish: @escaping @MainActor () -> Void, onEnd: @escaping @MainActor () -> Void) {
        self.onFinish = onFinish
        self.onEnd = onEnd
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        onFinish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) {
        onEnd()
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: any Error
    ) {
        onEnd()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onEnd()
    }
}
