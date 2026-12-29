// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import WebKit

#if os(macOS)
import AppKit
#endif

/// The editor's web view and its bridge: it makes the locked view (`EditorConfiguration`), loads the
/// page, answers the editing script's messages in the editor's world, and drives the script for the
/// compose model (`ComposeEditing`). When the page's process ends it loads the page again with the
/// last body reported, so nothing reported is lost.
@MainActor
final class EditorController: NSObject {
    private weak var events: (any ComposeEditorEvents)?
    private(set) weak var webView: EditorWebView?
    private let allowRemote: Bool
    private let onUnavailable: @MainActor () -> Void
    /// The body as last reported (or as it started): what a page loaded again holds.
    private(set) var lastHTML: String
    /// Serves the `cid:` pictures: the compose model's, and those pasted, which show at once.
    private(set) var cids: CIDSchemeHandler
    /// Where the view comes from, made ahead.
    private var spares: SpareWebViews = .shared
    /// The wait for the page's first load, measured.
    private var wait: PageWait?
    private var given: [String: CIDPicture]
    private var pasted: [String: CIDPicture] = [:]
    /// Our own page load is due: nothing else loads.
    var allowsLoad = false
    /// How many times the page has finished loading.
    private(set) var loads = 0
    /// When the page's process ended, those within `endWindow` of now: a page that keeps bringing
    /// it down is given up after `reloadsAllowed` of them; one that held for longer starts afresh.
    private var ends: [Date] = []
    static let reloadsAllowed = 3
    static let endWindow: TimeInterval = 30
    /// The clock the ends are timed by.
    var now: @MainActor () -> Date = { Date() }
    /// The focus was asked for before the page loaded: it is given once it has.
    private var focusOnLoad = false
    /// The script sent last without waiting for it (`send`), which `settle()` waits behind.
    private var lastSent: Task<Void, Never>?

    init(
        html: String, allowRemote: Bool, pictures: [String: CIDPicture], events: (any ComposeEditorEvents)?,
        onUnavailable: @escaping @MainActor () -> Void = {}
    ) {
        self.events = events
        self.allowRemote = allowRemote
        self.onUnavailable = onUnavailable
        lastHTML = html
        given = pictures
        cids = CIDSchemeHandler(pictures: pictures)
    }

    /// The locked web view, its page loading once the rule list is on: the view made ahead in
    /// `spares`, its process already up, or a new one when none is ready.
    func makeWebView(spares: SpareWebViews = .shared) -> EditorWebView {
        self.spares = spares
        let script = EditorConfiguration.userScript(EditorScript.source(allowRemote: allowRemote))
        let webView: EditorWebView
        if let spare = spares.take(.editor, as: EditorWebView.self) {
            _ = spare.cids.update(cids.pictures)
            cids = spare.cids
            webView = spare.view
            wait = PageWait(.editor, spare: true)
            EditorConfiguration.equip(webView.configuration.userContentController, script: script, bridge: self)
        } else {
            let configuration = EditorConfiguration.make(
                allowRemote: allowRemote, cidHandler: cids, script: script, bridge: self)
            webView = EditorWebView(frame: .zero, configuration: configuration)
            wait = PageWait(.editor, spare: false)
        }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        #if os(iOS)
        // Normal text at the owner's text size, as the fields around it.
        webView.pageZoom = EditorPage.zoom(bodySize: UIFont.preferredFont(forTextStyle: .body).pointSize)
        #endif
        self.webView = webView
        load()
        return webView
    }

    /// The view goes: the page is read once more and handed to the model (a Mac window closed right
    /// after typing keeps it), then the bridge lets go of this controller. The reading holds the
    /// view until it is done.
    func dismantle() {
        guard let webView else { return }
        let lastRead = Task { [self] () -> EditorChange? in
            let read = loads > 0 ? await currentContent() : nil
            webView.configuration.userContentController.removeAllScriptMessageHandlers()
            webView.stopLoading()
            return read
        }
        events?.editorGoing(lastRead)
    }

    private func load() {
        guard let webView else { return }
        allowsLoad = true
        EditorConfiguration.load(
            webView, page: EditorPage.html(content: lastHTML, allowRemote: allowRemote), allowRemote: allowRemote,
            onUnavailable: onUnavailable)
    }

    /// The compose model's pictures, which can change while the page shows (one inserted): a new one
    /// is asked for again by the pictures in the page.
    func picturesCame(_ pictures: [String: CIDPicture]) {
        given = pictures
        guard cids.update(given.merging(pasted) { mine, _ in mine }), loads > 0 else { return }
        send(ReadingConfiguration.cidRefetchScript)
    }

    /// Runs `body` (a function's body) in the editor's world; its answer, or nil when it failed.
    @discardableResult
    func run(_ body: String, _ arguments: [String: Any] = [:]) async -> Any? {
        guard let webView else { return nil }
        do {
            return try await webView.callAsyncJavaScript(
                body, arguments: arguments, in: nil, contentWorld: EditorConfiguration.world)
        } catch {
            return nil
        }
    }

    /// Runs `body` in the editor's world without waiting for it.
    private func send(_ body: String, _ arguments: [String: String] = [:]) {
        lastSent = Task { _ = await run(body, arguments) }
    }

    /// Returns once every script sent before it has been run by the page, and what the page told
    /// the app on the way has reached it: a round trip through the page behind the last one sent.
    func settle() async {
        await lastSent?.value
        await run("return null")
    }
}

extension EditorController: ComposeEditing {
    func apply(_ command: EditorCommand) {
        var (name, value, text) = ("", "", "")
        if case let .link(url, shown) = command {
            name = "link"
            if let url {
                // Only a link that could be opened: never one that would run.
                guard LinkPolicy.isOpenable(url) else { return }
                value = url.absoluteString
            }
            text = shown ?? ""
        } else if let wire = command.wire {
            (name, value) = wire
        } else {
            return
        }
        send("outwrightEditor.apply(name, value, text)", ["name": name, "value": value, "text": text])
    }

    func insertPicture(contentID: String) {
        send("outwrightEditor.insertPicture(id)", ["id": contentID])
    }

    func replaceSignature(html: String, addingWhenMissing: Bool) {
        let add = addingWhenMissing ? "yes" : ""
        send("outwrightEditor.replaceSignature(html, add === \"yes\")", ["html": html, "add": add])
    }

    /// The page as it is now; nil when it can't be read. Before the page has loaded nothing can have
    /// been typed in it, so it answers at once: a page waits for WebKit's process to start, which on a
    /// busy phone takes seconds, and Send reads the editor first.
    func currentContent() async -> EditorChange? {
        guard loads > 0, let answer = await run("return outwrightEditor.content()"),
            case .changed(let change)? = EditorMessage(
                (answer as? [String: Any] ?? [:]).merging(["kind": "change"]) { _, kind in kind })
        else { return nil }
        lastHTML = change.html
        return change
    }

    /// Gives the body the focus, the caret where it was, or at the top when it never was in the
    /// body; asked before the page has loaded, once it has.
    func focus() {
        guard let webView else { return }
        guard loads > 0 else {
            focusOnLoad = true
            return
        }
        #if os(macOS)
        webView.window?.makeFirstResponder(webView)
        #else
        webView.becomeFirstResponder()
        #endif
        send("outwrightEditor.focus()")
    }

    /// A finger came down on the editor: before the page has loaded there is nothing for the tap to
    /// land on, so the body takes the focus once it has.
    func touched() {
        if loads == 0 { focusOnLoad = true }
    }
}

extension EditorController: WKScriptMessageHandlerWithReply {
    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        // The bridge is in our world only, where only our script runs; and only from our page.
        guard message.frameInfo.isMainFrame,
            let read = EditorMessage(message.body)
        else {
            replyHandler(nil, nil)
            return
        }
        guard let events else {
            replyHandler(nil, nil)
            return
        }
        switch read {
        case .changed(let change):
            lastHTML = change.html
            events.editorChanged(change)
            replyHandler(nil, nil)
        case .edited:
            events.editorEdited()
            replyHandler(nil, nil)
        case .selected(let selection):
            events.editorSelected(selection)
            replyHandler(nil, nil)
        case .focused(let focused):
            events.editorFocused(focused)
            replyHandler(nil, nil)
        case let .pasted(pictures, failed):
            Task {
                let ids = await events.editorPasted(pictures, failed: failed)
                serve(ids, pictures)
                replyHandler(Self.answer(ids), nil)
            }
        case let .dropped(files, failed):
            Task {
                await events.editorDropped(files, failed: failed)
                replyHandler(nil, nil)
            }
        case .remote(let urls):
            Task { replyHandler(Self.answer(await events.editorFetched(urls)), nil) }
        }
    }

    /// Content ids as the script reads them: null for a picture not added.
    private static func answer(_ ids: [String?]) -> [Any] {
        ids.map { id in id.map { $0 as Any } ?? NSNull() }
    }

    /// The pictures the model took, served by the content ids it gave from now on, so they show at once.
    private func serve(_ ids: [String?], _ pictures: [EditorMessage.PastedPicture]) {
        for (id, picture) in zip(ids, pictures) {
            guard let id else { continue }
            pasted[CIDSchemeHandler.normalize(id)] = CIDPicture(type: picture.type, data: picture.data)
        }
        _ = cids.update(given.merging(pasted) { mine, _ in mine })
    }
}

extension EditorController: WKNavigationDelegate, WKUIDelegate {
    /// Only our own page load runs; a link is not followed (the owner is writing), nor anything else.
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let decision = ReadingNavigation.decide(
            url: navigationAction.request.url, isOther: navigationAction.navigationType == .other,
            isMainFrame: navigationAction.targetFrame?.isMainFrame == true,
            linkActivated: navigationAction.navigationType == .linkActivated, allowsLoad: allowsLoad)
        if decision == .load {
            allowsLoad = false
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        loads += 1
        // The next editor's view is made now, once this one no longer waits for a process.
        if loads == 1 { wait?.end() }
        if focusOnLoad {
            focusOnLoad = false
            focus()
        }
    }

    /// The page's process ended (memory, a crash): the page loads again with the last body reported.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let ended = now()
        ends.removeAll { ended.timeIntervalSince($0) >= Self.endWindow }
        guard ends.count < Self.reloadsAllowed else {
            onUnavailable()
            return
        }
        ends.append(ended)
        allowsLoad = true
        webView.loadHTMLString(EditorPage.html(content: lastHTML, allowRemote: allowRemote), baseURL: nil)
    }

    /// No window opens.
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }
}

/// The editor's web view. On the Mac its right-click menu keeps editing, copying and looking up;
/// opening, downloading and sharing, which would fetch or open what the owner has not seen the
/// address of, are gone.
final class EditorWebView: WKWebView {
    #if os(macOS)
    static let menuRemoved: Set<String> = [
        "WKMenuItemIdentifierOpenLink", "WKMenuItemIdentifierOpenLinkInNewWindow",
        "WKMenuItemIdentifierDownloadLinkedFile", "WKMenuItemIdentifierDownloadImage",
        "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierShareMenu", "WKMenuItemIdentifierReload",
        "WKMenuItemIdentifierSearchWeb", "WKMenuItemIdentifierOpenFrameInNewWindow",
        "WKMenuItemIdentifierDownloadMedia", "WKMenuItemIdentifierOpenMediaInNewWindow"
    ]

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items where Self.menuRemoved.contains(item.identifier?.rawValue ?? "") {
            menu.removeItem(item)
        }
    }
    #endif
}
