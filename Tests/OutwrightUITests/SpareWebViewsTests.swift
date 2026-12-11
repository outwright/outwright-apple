// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import SwiftUI
import Synchronization
import Testing
import WebKit

@testable import OutwrightUI

/// A message's body and the compose editor open in a web view made ahead, whose WebKit process is
/// already running, instead of waiting for one of their own to start. (The editor in a spare, its
/// script and bridge: `EditorScriptTests`.)
@MainActor @Suite struct SpareWebViewsTests {
    /// A one-pixel PNG.
    private static let pixel = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")

    /// `spares` with a spare of `kind` ready, or nil when none was ready in time.
    private func ready(_ spares: SpareWebViews, _ kind: SpareWebViews.Kind) async throws -> SpareWebViews? {
        spares.prepare(kind)
        try await waitUntil { spares.hasReady(kind) }
        return spares.hasReady(kind) ? spares : nil
    }

    /// The WebKit process a view's page runs in, by WebKit's own count, read for the test only; nil
    /// when this WebKit doesn't tell it.
    private func process(_ webView: WKWebView) -> Int32? {
        guard webView.responds(to: NSSelectorFromString("_webProcessIdentifier")) else { return nil }
        return (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value
    }

    /// A spare is handed out once, and only once its own page has loaded; another is made on asking.
    @Test(arguments: [SpareWebViews.Kind.reader, .editor]) func aSpareIsHandedOutOnce(kind: SpareWebViews.Kind)
        async throws
    {
        let spares = SpareWebViews()
        #expect(spares.take(kind, as: WKWebView.self) == nil, "nothing is ready before it is made")
        let first = try #require(try await ready(spares, kind)?.take(kind, as: WKWebView.self))
        #expect(spares.take(kind, as: WKWebView.self) == nil, "a spare is never handed out twice")
        let second = try #require(try await ready(spares, kind)?.take(kind, as: WKWebView.self))
        #expect(first.view !== second.view)
    }

    /// Taking a spare makes the next one, so the page after it finds one too.
    @Test func takingASpareMakesTheNext() async throws {
        let spares = try #require(try await ready(SpareWebViews(), .reader))
        _ = try #require(spares.take(.reader, as: WKWebView.self))
        try await waitUntil { spares.hasReady(.reader) }
        #expect(spares.hasReady(.reader))
    }

    /// A spare whose process ended is not handed out, and another is made in its place. (WebKit
    /// tells of a process the system ended, which a test can't bring about: the notice is given as
    /// WebKit gives it, to the spare's own delegate.)
    @Test func aSpareWhoseProcessEndedIsReplaced() async throws {
        let spares = try #require(try await ready(SpareWebViews(), .reader))
        let dead = try #require(spares.readyView(.reader))
        let delegate = try #require(dead.navigationDelegate)
        delegate.webViewWebContentProcessDidTerminate?(dead)
        #expect(spares.take(.reader, as: WKWebView.self) == nil, "the ended spare is never handed out")
        try await waitUntil { spares.readyView(.reader).map { $0 !== dead } == true }
        let spare = try #require(spares.take(.reader, as: WKWebView.self))
        #expect(spare.view !== dead)
    }

    /// The page loaded into a spare runs in the process the spare already had.
    @Test func aSparesPageRunsInTheProcessAlreadyUp() async throws {
        let spares = try #require(try await ready(SpareWebViews(), .editor))
        let spare = try #require(spares.take(.editor, as: WKWebView.self))
        let before = try #require(process(spare.view))
        #expect(before > 0)
        try #require(try await loaded(spare.view, EditorPage.html(content: "<p>Hej</p>", allowRemote: false)))
        #expect(process(spare.view) == before)
    }

    /// A spare carries no rule list of its own into the page: with pictures allowed they are fetched,
    /// and nothing else; without, nothing.
    @Test(arguments: [false, true]) func aSparesPageFetchesWhatItsOwnRulesAllow(allowRemote: Bool) async throws {
        let seen = Mutex<[String]>([])
        let server = FakeHTTPServer { request in
            seen.withLock { $0.append(request.path) }
            return FakeHTTPResponse(status: 404)
        }
        let port = try await server.start()
        defer { server.stop() }
        let base = "http://127.0.0.1:\(port)"
        let spares = try #require(try await ready(SpareWebViews(), .editor))
        let spare = try #require(spares.take(.editor, as: WKWebView.self))
        let content = #"<p>Hej</p><img src="\#(base)/picture.png"><iframe src="\#(base)/frame"></iframe>"#
        try #require(
            try await loaded(spare.view, EditorPage.html(content: content, allowRemote: allowRemote), allowRemote))
        // The page finishes loading once every load it started has ended: each was asked of the server
        // by then.
        #expect(seen.withLock { $0 } == (allowRemote ? ["/picture.png"] : []))
    }

    /// A message's body takes the spare, which shows that message's `cid:` pictures; those that
    /// come later go to the handler the spare's view asks.
    @Test func aMessageTakesTheSpareAndShowsItsOwnPictures() async throws {
        let picture = CIDPicture(type: "image/png", data: try #require(Self.pixel))
        let spares = try #require(try await ready(SpareWebViews(), .reader))
        let reader = LockedWebView(
            html: "", source: UUID(), pictures: ["a@example.org": picture], allowRemote: false, dark: false,
            adaptsColors: true, height: .constant(0), onLink: { _ in }, onUnavailable: {}, spares: spares)
        let coordinator = reader.makeCoordinator()
        let view = reader.made(coordinator) { WKWebView(frame: .zero, configuration: $0) }
        #expect(spares.hasReady(.reader) == false, "the spare was taken")
        let page = ReadingConfiguration.page(html: #"<img src="cid:a@example.org">"#, allowRemote: false)
        try #require(try await loaded(view, page))
        let shown = try await view.callAsyncJavaScript(
            "const i = document.images[0]; if (!i.complete) await new Promise(done => { i.onload = done; i.onerror = done }); return i.naturalWidth",
            arguments: [:], in: nil, contentWorld: .page) as? Int
        #expect(shown == 1)
        coordinator.picturesCame(["a@example.org": picture, "b@example.org": picture], in: view)
        #expect(coordinator.cids.pictures.keys.sorted() == ["a@example.org", "b@example.org"])
    }

    /// `page` loaded into `webView` with the rule list of `allowRemote` on it, as every page is;
    /// true once it finished.
    private func loaded(_ webView: WKWebView, _ page: String, _ allowRemote: Bool = false) async throws -> Bool {
        let loads = SpareLoadWatch()
        webView.navigationDelegate = loads
        EditorConfiguration.load(webView, page: page, allowRemote: allowRemote) {}
        try await waitUntil { loads.finished }
        return loads.finished
    }
}

@MainActor private final class SpareLoadWatch: NSObject, WKNavigationDelegate {
    var finished = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        finished = true
    }
}
