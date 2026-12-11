// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Synchronization
import Testing
import WebKit

@testable import OutwrightUI

/// The compose editor's page is locked as a message being read: nothing of its content runs and
/// nothing is fetched but pictures the owner allowed, while our own script runs in a world of its own.
@MainActor @Suite struct EditorLockingTests {
    /// A script of the test's own in the editor's world: it answers who it is.
    private static let probe = EditorConfiguration.userScript(
        "globalThis.outwrightProbe = () => 'ours';")

    /// The editor's web view holding `content`, loaded through the editor's own path (the rule list
    /// on, then the page); nil when it never finished loading.
    private func loaded(
        _ content: String, allowRemote: Bool = false, script: WKUserScript = probe
    ) async throws -> WKWebView? {
        let configuration = EditorConfiguration.make(
            allowRemote: allowRemote, cidHandler: CIDSchemeHandler(pictures: [:]), script: script)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        let loads = LoadWatch()
        webView.navigationDelegate = loads
        EditorConfiguration.load(
            webView, page: EditorPage.html(content: content, allowRemote: allowRemote), allowRemote: allowRemote
        ) {}
        try await waitUntil("the page loaded") { loads.finished }
        return webView
    }

    /// The content's script and event handlers never run, ours does, in the editor's world.
    @Test func ourScriptRunsAndThePagesDoesNot() async throws {
        let content = #"<p>Hej</p><script>document.title='ran'</script><img src=x onerror="document.title='ran'">"#
            + #"<body onload="document.title='ran'">"#
        let webView = try #require(try await loaded(content))
        // The picture's error has been handled once it is complete: its state and its event are set
        // in one task.
        try await waitUntilAsync("the picture failed") {
            (try? await webView.evaluateJavaScript("document.images[0].complete")) as? Bool == true
        }
        let title = try await webView.evaluateJavaScript("document.title") as? String
        #expect(title != "ran")
        let answer = try await webView.callAsyncJavaScript(
            "return outwrightProbe()", arguments: [:], in: nil, contentWorld: EditorConfiguration.world) as? String
        #expect(answer == "ours")
        let pageSees = try await webView.evaluateJavaScript("typeof globalThis.outwrightProbe") as? String
        #expect(pageSees == "undefined", "the page's world can't reach our script")
    }

    /// With pictures not allowed nothing is requested: not a remote picture, a frame, a style sheet
    /// or a form; with them allowed, only the pictures.
    @Test(arguments: [false, true]) func nothingIsFetched(allowRemote: Bool) async throws {
        let seen = Mutex<[String]>([])
        let server = FakeHTTPServer { request in
            seen.withLock { $0.append(request.path) }
            return FakeHTTPResponse(status: 404)
        }
        let port = try await server.start()
        defer { server.stop() }
        let base = "http://127.0.0.1:\(port)"
        let content = #"<p>Hej</p><img src="\#(base)/picture.png"><iframe src="\#(base)/frame"></iframe>"#
            + #"<link rel="stylesheet" href="\#(base)/style.css"><div style="background:url(\#(base)/background.png)">x</div>"#
            + #"<form action="\#(base)/form" method="post"><input name="a" value="b"></form>"#
            + #"<meta http-equiv="refresh" content="0; url=\#(base)/refresh">"#
        // The page finishes loading once every load it started has ended (the picture, the frame, the
        // style sheet, the background its first layout asked for): each was asked of the server by then.
        _ = try #require(try await loaded(content, allowRemote: allowRemote))
        let paths = seen.withLock { $0 }.sorted()
        #expect(paths == (allowRemote ? ["/background.png", "/picture.png"] : []))
    }

    /// The body is written in: text put in by our script's world changes the body's text.
    @Test func theBodyIsEditable() async throws {
        let webView = try #require(try await loaded("<p>Hej</p>"))
        let typed = try await webView.callAsyncJavaScript(
            """
            const range = document.createRange();
            range.selectNodeContents(document.body);
            range.collapse(false);
            const selection = getSelection();
            selection.removeAllRanges();
            selection.addRange(range);
            document.execCommand("insertText", false, " Bo");
            return document.body.textContent;
            """, arguments: [:], in: nil, contentWorld: EditorConfiguration.world) as? String
        #expect(typed?.contains("Hej Bo") == true)
    }
}

@MainActor private final class LoadWatch: NSObject, WKNavigationDelegate {
    var finished = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        finished = true
    }
}
