// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import SwiftUI
import WebKit

#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// A message's HTML in the locked web view (`ReadingConfiguration`), as tall as its content, on the
/// phone and on the Mac. Every navigation is cancelled; a tapped or clicked link is handed to
/// `onLink`, which shows its address.
@MainActor struct LockedWebView {
    let html: String
    /// The content the HTML is of: its page is made once for it and the look.
    let source: UUID
    /// The pictures of the message's own its HTML shows by `cid:`.
    let pictures: [String: CIDPicture]
    let allowRemote: Bool
    /// The app is in dark mode: the page's colours are turned for it unless `adaptsColors` is off.
    let dark: Bool
    let adaptsColors: Bool
    @Binding var height: CGFloat
    let onLink: (URL) -> Void
    /// The rule list couldn't be compiled: nothing was loaded, and the caller shows the text instead.
    let onUnavailable: () -> Void
    /// The page has loaded and been laid out, by the web view of this number.
    var onShown: (Int) -> Void = { _ in }
    /// The web view of this number has just been made, before it can load anything.
    var onMade: (Int) -> Void = { _ in }
    /// Where the view comes from, made ahead.
    var spares: SpareWebViews = .shared

    func makeCoordinator() -> Coordinator {
        Coordinator(
            height: $height, onLink: onLink, onShown: onShown, onUnavailable: onUnavailable, pictures: pictures)
    }

    /// The web view, its page loaded once the rule list is ready.
    private func load(_ webView: WKWebView, _ coordinator: Coordinator) {
        onMade(coordinator.number)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        let key = ReadingPages.Key(source: source, allowRemote: allowRemote, dark: dark, adaptsColors: adaptsColors)
        let (html, allowRemote, onUnavailable) = (html, allowRemote, onUnavailable)
        Task {
            // Made away from the main actor, once for the content and look.
            let page = await ReadingPages.shared.page(html, key: key)
            coordinator.page = page
            ReadingRuleLists.list(allowRemote: allowRemote) { list in
                // Fail closed: without the rule list nothing of the HTML is loaded.
                guard let list else {
                    onUnavailable()
                    return
                }
                ReadingConfiguration.whenCookiesRefused {
                    ReadingConfiguration.use(list, on: webView)
                    coordinator.allowsLoad = true
                    webView.loadHTMLString(page, baseURL: nil)
                }
            }
        }
    }

    /// The spare made ahead, its process already up (`SpareWebViews`), or a new view when none is
    /// ready; its `cid:` pictures served by the coordinator's handler, which those that come later
    /// go to.
    func made<View: WKWebView>(
        _ coordinator: Coordinator, _ make: (WKWebViewConfiguration) -> View
    ) -> View {
        if let spare = spares.take(.reader, as: View.self) {
            coordinator.adopt(spare.cids)
            coordinator.wait = PageWait(.reader, spare: true)
            return spare.view
        }
        coordinator.wait = PageWait(.reader, spare: false)
        return make(ReadingConfiguration.make(allowRemote: allowRemote, cidHandler: coordinator.cids))
    }
}

#if os(iOS)
extension LockedWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let webView = made(context.coordinator) { WKWebView(frame: .zero, configuration: $0) }
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        context.coordinator.observe(webView)
        load(webView, context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.picturesCame(pictures, in: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        webView.stopLoading()
        Task { await ReadingConfiguration.forget() }
    }
}
#else
extension LockedWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> LockedPageView {
        let webView = made(context.coordinator) { LockedPageView(frame: .zero, configuration: $0) }
        webView.underPageBackgroundColor = .clear
        MacMessagePrinting.shows(source, in: webView)
        load(webView, context.coordinator)
        return webView
    }

    func updateNSView(_ webView: LockedPageView, context: Context) {
        context.coordinator.picturesCame(pictures, in: webView)
    }

    static func dismantleNSView(_ webView: LockedPageView, coordinator: Coordinator) {
        webView.stopLoading()
        Task { await ReadingConfiguration.forget() }
    }
}
#endif

extension LockedWebView {
    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let height: Binding<CGFloat>
        let onLink: (URL) -> Void
        let onShown: (Int) -> Void
        /// This web view's number, apart from every other made while the app runs.
        let number: Int
        private static var made = 0
        /// The page can't be shown: the caller shows the plain text instead.
        let onUnavailable: () -> Void
        var allowsLoad = false
        /// Our own page, kept to load it again once after its process ended.
        var page = ""
        /// The body has been shown: from then on only a second process end gives it up.
        private var shown = false
        /// Serves the page's `cid:` pictures, those that come later too.
        private(set) var cids: CIDSchemeHandler
        /// The wait for this page's first showing, measured.
        var wait: PageWait?
        /// Pictures came before the page was shown: it asks for them again once it is.
        private var refetchOnShow = false
        private var reloaded = false
        /// The view was made ahead (`SpareWebViews`).
        private var fromSpare = false
        private var observation: NSKeyValueObservation?

        init(
            height: Binding<CGFloat>, onLink: @escaping (URL) -> Void, onShown: @escaping (Int) -> Void,
            onUnavailable: @escaping () -> Void, pictures: [String: CIDPicture] = [:]
        ) {
            cids = CIDSchemeHandler(pictures: pictures)
            Self.made &+= 1
            number = Self.made
            self.height = height
            self.onLink = onLink
            self.onShown = onShown
            self.onUnavailable = onUnavailable
        }

        /// The view is a spare with a handler of its own: it serves this page's pictures from now on.
        func adopt(_ handler: CIDSchemeHandler) {
            _ = handler.update(cids.pictures)
            cids = handler
            fromSpare = true
        }

        #if os(iOS)
        func observe(_ webView: WKWebView) {
            observation = webView.scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, change in
                guard let size = change.newValue else { return }
                Task { @MainActor in self?.setHeight(size.height) }
            }
        }

        func stop() {
            observation?.invalidate()
            observation = nil
        }
        #endif

        /// The content's pictures, which can come after its text: new ones go into the page shown,
        /// in the same web view, so it keeps its place and height.
        func picturesCame(_ pictures: [String: CIDPicture], in webView: WKWebView) {
            guard cids.update(pictures) else { return }
            if shown {
                refetch(in: webView)
            } else {
                refetchOnShow = true
            }
        }

        /// The page asks for its `cid:` pictures again; on the Mac it is measured once they are in.
        private func refetch(in webView: WKWebView) {
            refetchOnShow = false
            webView.callAsyncJavaScript(
                ReadingConfiguration.cidRefetchScript, arguments: [:], in: nil, in: .page
            ) { _ in
                #if os(macOS)
                (webView as? LockedPageView)?.measure()
                #endif
            }
        }

        /// Sets the body's height, clamped, when it moved.
        func setHeight(_ value: CGFloat) {
            let clamped = min(max(value, 20), 200_000)
            if abs(height.wrappedValue - clamped) > 1 { height.wrappedValue = clamped }
        }

        /// Only our own page load runs; everything else is cancelled, and a link goes to the owner.
        func webView(
            _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            let decision = ReadingNavigation.decide(
                url: navigationAction.request.url, isOther: navigationAction.navigationType == .other,
                isMainFrame: navigationAction.targetFrame?.isMainFrame == true,
                linkActivated: navigationAction.navigationType == .linkActivated, allowsLoad: allowsLoad)
            switch decision {
            case .load:
                allowsLoad = false
                decisionHandler(.allow)
            case .cancel:
                decisionHandler(.cancel)
            case .link(let url):
                decisionHandler(.cancel)
                onLink(url)
            }
        }

        /// The page is laid out (nothing is drawn before it is whole): the body takes its place.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
            show(webView)
        }

        /// Shown as far as it got, rather than a spinner for ever.
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) {
            show(webView)
        }

        /// The body takes its place; on the Mac, once its page is measured, and measured again
        /// whenever its width changes.
        private func show(_ webView: WKWebView) {
            wait?.end()
            webView.evaluateJavaScript(ReadingConfiguration.unfocusScript)
            if refetchOnShow { refetch(in: webView) }
            #if os(macOS)
            if let page = webView as? LockedPageView {
                page.onHeight = { [weak self] in self?.setHeight($0) }
                page.measure { [weak self] in
                    guard let self else { return }
                    self.shown = true
                    self.onShown(self.number)
                }
                return
            }
            #endif
            #if os(iOS)
            // Measured before it shows, so it takes its place at its height in one step.
            let laidOut = webView.scrollView.contentSize.height
            if laidOut > 0 { setHeight(laidOut) }
            #endif
            shown = true
            onShown(number)
        }

        /// Our own page never started: the plain text stands in, rather than a spinner for ever. A
        /// navigation cancelled here (a link, a redirect, a frame) fails too, and changes nothing.
        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: any Error
        ) {
            let error = error as NSError
            if ReadingFailure.needsText(domain: error.domain, code: error.code, shown: shown) {
                onUnavailable()
            }
        }

        /// The page's process ended (hostile HTML can bring it down): before it showed, the plain text
        /// stands in; a body already read loads again once.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            switch ReadingFailure.afterTermination(shown: shown, reloaded: reloaded, fromSpare: fromSpare) {
            case .showText:
                onUnavailable()
            case .reload:
                reloaded = true
                // A spare's page not yet loading: its own load, still to come, starts a process.
                guard !page.isEmpty else { return }
                allowsLoad = true
                webView.loadHTMLString(page, baseURL: nil)
            }
        }

        /// A link meant for a new window is shown the same way, and no window opens.
        func webView(
            _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url { onLink(url) }
            return nil
        }
    }
}

/// The rule lists, compiled once and kept in a folder of the app's own (`folder`): compiling one
/// took up to two seconds, on every message opened. A stored list is found by the hash of its rules,
/// so a changed rule is never answered by an older list.
@MainActor
enum ReadingRuleLists {
    private static var lists: [Bool: WKContentRuleList] = [:]
    private static var waiting: [Bool: [(WKContentRuleList?) -> Void]] = [:]
    /// Lists stored under identifiers of earlier rules were removed this run.
    private static var tidied = false

    static func list(allowRemote: Bool, _ done: @escaping (WKContentRuleList?) -> Void) {
        if let list = lists[allowRemote] {
            done(list)
            return
        }
        if waiting[allowRemote] != nil {
            waiting[allowRemote]?.append(done)
            return
        }
        waiting[allowRemote] = [done]
        let rules = ReadingConfiguration.rules(allowRemote: allowRemote)
        let name = identifier(allowRemote: allowRemote)
        guard let store = store() else {
            finish(allowRemote, nil)
            return
        }
        store.lookUpContentRuleList(forIdentifier: name) { found, _ in
            if let found {
                finish(allowRemote, found)
                return
            }
            store.compileContentRuleList(forIdentifier: name, encodedContentRuleList: rules) { list, _ in
                finish(allowRemote, list)
            }
        }
    }

    /// Where the compiled lists are kept: a folder of the app's own in its container.
    static var folder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ContentRules", isDirectory: true)
    }

    private static func store() -> WKContentRuleListStore? {
        guard let folder else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return WKContentRuleListStore(url: folder)
    }

    private static func identifier(allowRemote: Bool) -> String {
        "outwright.reading." + ReadingConfiguration.fingerprint(ReadingConfiguration.rules(allowRemote: allowRemote))
    }

    private static func finish(_ allowRemote: Bool, _ list: WKContentRuleList?) {
        if let list { lists[allowRemote] = list }
        let callers = waiting[allowRemote] ?? []
        waiting[allowRemote] = nil
        for caller in callers { caller(list) }
        if lists.count == 2 { removeEarlierLists() }
    }

    /// Once a run, with the current lists ready: every list of ours stored under another identifier
    /// (earlier rules, earlier names) is removed, so old compiled rules don't pile up.
    private static func removeEarlierLists() {
        guard !tidied, let store = store() else { return }
        tidied = true
        let current: Set<String> = [identifier(allowRemote: false), identifier(allowRemote: true)]
        store.getAvailableContentRuleListIdentifiers { identifiers in
            for old in identifiers ?? [] where old.hasPrefix("outwright.") && !current.contains(old) {
                store.removeContentRuleList(forIdentifier: old) { _ in }
            }
        }
    }

    /// Readies what a message's body and the compose editor need before one is opened: both rule
    /// lists, and a view of each made ahead with its process running (`SpareWebViews`).
    static func warmUp() {
        list(allowRemote: true) { _ in }
        SpareWebViews.shared.warmUp()
    }
}
