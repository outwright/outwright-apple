// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import OutwrightClientFakes
import SwiftUI
import Synchronization
import Testing
import WebKit

@testable import OutwrightUI

/// The message in a real locked web view on the Mac: one window and one view that load page after
/// page, as the reading pane does. What the page may ask for (the focus, edits, pictures it has not
/// got yet), how tall it shows, how it looks in dark mode, and the views made ahead.
@MainActor @Suite(.serialized) struct ReadingWebViewScenarioTests {
    private static let pixel =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
    private static let redPixel =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"
    private static let clearPicture =
        "iVBORw0KGgoAAAANSUhEUgAAABQAAAAUCAYAAACNiR0NAAAAFUlEQVR4nGNgGAWjYBSMglEwCqgDAAZUAAGDHP/NAAAAAElFTkSuQmCC"
    private static let clearPixel =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="

    /// The page's focused element, looking into open shadow roots, by its tag name.
    private static let deepFocus = """
        (() => { let e = document.activeElement; while (e && e.shadowRoot && e.shadowRoot.activeElement) e = e.shadowRoot.activeElement; return e ? e.localName : null; })()
        """

    @Test(.scenario) func pagesInTheLockedViewAndTheViewsMadeAhead() async throws {
        let shown = Shown()
        let coordinator = LockedWebView.Coordinator(
            height: Binding(get: { shown.height }, set: { shown.height = $0 }), onLink: { _ in },
            onShown: { _ in shown.count += 1 }, onUnavailable: {})
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = LockedPageView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 300),
            configuration: ReadingConfiguration.make(allowRemote: false, cidHandler: coordinator.cids))
        window.contentView?.addSubview(view)
        view.navigationDelegate = coordinator
        defer { window.close() }

        /// Loads `html` as the pane does (`wrapped`: through the page the app makes) and waits until shown.
        @MainActor func show(_ html: String, wrapped: Bool = true) async throws {
            let before = shown.count
            coordinator.allowsLoad = true
            view.loadHTMLString(wrapped ? ReadingConfiguration.page(html: html, allowRemote: false) : html, baseURL: nil)
            try await waitUntil("the page shown") { shown.count > before }
        }
        @MainActor func script(_ source: String) async throws -> Any? { try await view.evaluateJavaScript(source) }

        try await step("a page that asks for the focus, to be written in or to scroll away, has nothing focused or editable") {
            let host = #"<div id="host"><template shadowrootmode="open"><b>kept</b></template></div>"#
            let link = #"<svg><a href="https://example.org/" autofocus><text y="20">x</text></a></svg>"#
            let asking = [
                #"<input autofocus>"# + host,
                host + link,
                host + #"<body tabindex="0" autofocus contenteditable><input autofocus></body>"#,
                #"<html contenteditable tabindex="0">"# + host + "<p>Lends the page its attributes</p></html>",
                host + #"<style>html, body { -webkit-user-modify: read-write !important }</style><p>Editable by style</p>"#,
                #"<div id="host"><template shadowrootmode="open"><b>kept</b><p contenteditable>In a root</p></template></div>"#
                    + #"<div contenteditable>By attribute</div>"#,
            ]
            for html in asking {
                try await show(html, wrapped: false)
                window.makeFirstResponder(view)
                try await runLoopTurned()
                #expect(try await script(Self.deepFocus) as? String == "body", "\(html)")
                let editable = try await script("""
                    (() => {
                      const all = (root) => [...root.querySelectorAll("*")].flatMap((e) => [e, ...(e.shadowRoot ? all(e.shadowRoot) : [])]);
                      return all(document).some((element) => element.isContentEditable);
                    })()
                    """) as? Bool
                #expect(editable == false, "a message's body is read, not written: \(html)")
                #expect(try await script("document.body.tabIndex >= 0 || document.documentElement.tabIndex >= 0") as? Bool == false)
                let drawn = try await script(
                    #"[...document.querySelectorAll("svg")].every((svg) => svg.getBoundingClientRect().height > 0)"#) as? Bool
                #expect(drawn == true, "a held-off SVG is still drawn")
                let kept = try await script(#"document.getElementById("host").shadowRoot?.textContent ?? """#) as? String
                #expect(kept?.hasPrefix("kept") == true)
            }
        }
        try await step("on screen, where WebKit does focus a field that asks, the shown page still has nothing focused") {
            window.orderFront(nil)
            let raw = LockedPageView(
                frame: CGRect(x: 0, y: 0, width: 400, height: 300),
                configuration: ReadingConfiguration.make(allowRemote: false, cidHandler: CIDSchemeHandler(pictures: [:])))
            window.contentView?.addSubview(raw)
            window.makeFirstResponder(raw)
            raw.loadHTMLString(#"<input autofocus>"#, baseURL: nil)
            try await waitUntilAsync("WebKit focuses an autofocus field here") {
                (try? await raw.evaluateJavaScript(Self.deepFocus)) as? String == "input"
            }
            raw.removeFromSuperview()
            window.makeFirstResponder(view)
            for html in [
                #"<input autofocus><p>x</p>"#,
                #"<div id="h"><template shadowrootmode="open"><input autofocus></template></div>"#,
                String(repeating: "<div autofocus>x</div>", count: 65) + "<input autofocus>",
            ] {
                try await show(html, wrapped: false)
                try await runLoopTurned()
                #expect(try await script(Self.deepFocus) as? String == "body", "\(html.prefix(60))")
            }
            try await show(#"<body autofocus><p>Readable</p></body>"#, wrapped: false)
            #expect(try await script("document.body.inert") as? Bool == false, "asking for the focus does not make it inert")
        }
        try await step("pictures that come after the text go into the page shown, which is not loaded again") {
            try await show(#"<p>Text</p><img id="logo" src="cid:logo@example.org">"#)
            let width = #"document.getElementById("logo").naturalWidth"#
            #expect(try await script(width) as? Int == 0, "no picture yet")
            let png = try #require(Data(base64Encoded: Self.pixel))
            let loaded = shown.count
            coordinator.picturesCame(
                [CIDSchemeHandler.normalize("logo@example.org"): CIDPicture(type: "image/png", data: png)], in: view)
            try await waitUntilAsync("the picture drawn") { (try? await script(width)) as? Int == 1 }
            #expect(shown.count == loaded, "the page was not loaded again")
        }
        try await step("a long message takes the page's height, whole, whatever it does to its window") {
            for (html, least, most) in [
                (#"<div style="height:900px">Long</div>"#, 900.0, 1000.0),
                (#"<style>html, body { height:100% }</style><div style="height:900px">Long</div>"#, 900.0, 1000.0),
                (#"<style>body { margin: 0 0 400px }</style><div style="height:900px">Long</div>"#, 1300.0, 1400.0),
                ("Hello", 0.0, 100.0),
            ] {
                view.setFrameSize(NSSize(width: 400, height: 1))
                try await show(html)
                #expect(shown.height >= least && shown.height < most, "\(html): \(shown.height)")
            }
        }
        try await step("shown at its height nothing is left below and nothing scrolls up and down of itself, a wide one scrolls sideways") {
            for html in [
                #"<div style="height:900px">Long</div>"#,
                #"<style>html { padding-bottom: 200px } body { margin: 0 0 400px }</style><div style="height:900px">L</div>"#,
                #"<style>html, body { height:100%; overflow:auto !important }</style><div style="height:900px">L</div>"#,
                #"<div style="width:900px; height:300px">Wide</div>"#,
            ] {
                view.setFrameSize(NSSize(width: 400, height: 1))
                try await show(html)
                let height = shown.height
                view.onHeight = nil
                view.setFrameSize(NSSize(width: 400, height: height))
                try await waitUntilAsync("the page at its new size") {
                    (try? await script("[innerWidth, innerHeight]")) as? [Int] == [400, Int(height)]
                }
                let numbers = try #require(try await script("""
                    (() => {
                      const root = document.documentElement;
                      const scrolls = (element, axis) => ["auto", "scroll"].includes(getComputedStyle(element)[axis]);
                      return [
                        Math.max(...[...document.body.getElementsByTagName("*")]
                          .map((element) => element.getBoundingClientRect().bottom), 0) - root.clientHeight,
                        scrolls(root, "overflowY") || scrolls(document.body, "overflowY") ? 1 : 0,
                        root.scrollWidth > root.clientWidth && scrolls(root, "overflowX") ? 1 : 0,
                      ];
                    })()
                    """) as? [NSNumber])
                #expect(numbers[0].doubleValue <= 0, "something of it out of sight below: \(html)")
                #expect(!numbers[1].boolValue, "it scrolls itself: \(html)")
                #expect(numbers[2].boolValue == html.contains("width:900px"), "sideways: \(html)")
            }
        }
        try await step("measured again at a new width, the space around the body still counts") {
            view.setFrameSize(NSSize(width: 400, height: 1))
            try await show(
                #"<style>html { padding-bottom: 200px } body { margin: 0 0 400px }</style><div style="height:900px">Long</div>"#)
            let first = shown.height
            #expect(first >= 1500 && first < 1600)
            let measured = Shown()
            view.onHeight = { measured.height = $0 }
            view.setFrameSize(NSSize(width: 500, height: first))
            try await waitUntil("measured again") { measured.height != 0 }
            #expect(measured.height >= 1500 && measured.height < 1600)
        }
        try await step("the right-click menu keeps copying and looking up and nothing that opens or fetches") {
            let ids = [
                "WKMenuItemIdentifierOpenLink", "WKMenuItemIdentifierOpenLinkInNewWindow",
                "WKMenuItemIdentifierDownloadLinkedFile", "WKMenuItemIdentifierCopyLink",
                "WKMenuItemIdentifierDownloadImage", "WKMenuItemIdentifierOpenImageInNewWindow",
                "WKMenuItemIdentifierCopyImage", "WKMenuItemIdentifierShareMenu", "WKMenuItemIdentifierCopy",
                "WKMenuItemIdentifierLookUp", "WKMenuItemIdentifierReload", "WKMenuItemIdentifierSearchWeb", "",
            ]
            let menu = NSMenu()
            for id in ids {
                let item = NSMenuItem(title: id, action: nil, keyEquivalent: "")
                item.identifier = NSUserInterfaceItemIdentifier(id)
                menu.addItem(item)
            }
            LockedPageView.lockDown(menu)
            #expect(menu.items.compactMap { $0.identifier?.rawValue } == [
                "WKMenuItemIdentifierCopyLink", "WKMenuItemIdentifierCopyImage", "WKMenuItemIdentifierCopy",
                "WKMenuItemIdentifierLookUp",
            ])
        }
        try await step("in dark mode a message's backgrounds are dark but not its pictures, as written when the owner asks") {
            let html = """
                <div style="display:flex">
                <div style="background:#f0f0f0;color:#202020;width:60px;height:60px"></div>
                <div style="background:#202020;width:60px;height:60px"></div>
                <img width="60" height="60" src="data:image/png;base64,\(Self.redPixel)">
                <img width="60" height="60" src="data:image/png;base64,\(Self.clearPicture)">
                <img width="60" height="60" src="data:image/png;base64,\(Self.clearPixel)">
                <img width="60" height="60" alt="Logo" src="https://example.org/logo.png">
                </div>
                """
            // Light block, dark block, red picture, transparent picture, spacer, a picture blocked from the web.
            @MainActor func render(dark: Bool, adaptsColors: Bool) async throws -> [Double] {
                let webView = WKWebView(
                    frame: CGRect(x: 0, y: 0, width: 420, height: 120),
                    configuration: ReadingConfiguration.make(allowRemote: false, cidHandler: CIDSchemeHandler(pictures: [:])))
                webView.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let loads = LoadWatch()
                webView.navigationDelegate = loads
                webView.loadHTMLString(
                    ReadingConfiguration.page(html: html, allowRemote: false, dark: dark, adaptsColors: adaptsColors),
                    baseURL: nil)
                try await waitUntil("the page loaded") { loads.finished }
                let image = try await webView.takeSnapshot(configuration: nil)
                let rect = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                let bitmap = try #require(rect.map(NSBitmapImageRep.init))
                let scale = Double(bitmap.pixelsWide) / 420
                @MainActor func sample(_ x: Double) throws -> NSColor {
                    let color = try #require(bitmap.colorAt(x: Int(x * scale), y: Int(30 * scale)))
                    return try #require(color.usingColorSpace(.sRGB))
                }
                let red = try sample(16 + 120 + 30)
                return [
                    try sample(16 + 30).brightnessComponent, try sample(16 + 90).brightnessComponent, red.redComponent,
                    red.greenComponent, red.blueComponent, try sample(16 + 210).brightnessComponent,
                    try sample(16 + 270).brightnessComponent, try sample(16 + 330).brightnessComponent,
                ]
            }
            let dark = try await render(dark: true, adaptsColors: true)
            #expect(dark[0] < 0.3 && dark[1] < 0.3, "both blocks dark")
            #expect(dark[2] > 0.8 && dark[3] < 0.25 && dark[4] < 0.25, "the picture keeps its colour")
            #expect(dark[5] > 0.7, "a transparent picture sits on a light plate")
            #expect(dark[6] < 0.3 && dark[7] < 0.3, "a spacer and a picture not loaded stay dark")
            let light = try await render(dark: false, adaptsColors: true)
            #expect(light[0] > 0.7 && light[1] < 0.3, "in light mode as written")
            let written = try await render(dark: true, adaptsColors: false)
            #expect(written[0] > 0.7 && written[1] < 0.3 && written[2] > 0.8 && written[3] < 0.25, "as written when asked")
        }
        try await step("what a page left in the shared store is gone once the readers forget it") {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = ReadingConfiguration.dataStore
            let store = WKWebView(frame: .zero, configuration: configuration)
            let site = "forgetting-test.example"
            let types = WKWebsiteDataStore.allWebsiteDataTypes()
            // WebKit's answers are awaited under the hang guard, so a store that never answers fails
            // the step instead of holding the run.
            @MainActor func left() async throws -> Bool {
                let records = Answer<Bool>()
                Task { @MainActor in
                    records.value = await ReadingConfiguration.dataStore.dataRecords(ofTypes: types)
                        .contains { $0.displayName == site }
                }
                try await waitUntil("the store listed what it holds") { records.value != nil }
                return records.value == true
            }
            var stored = false
            for _ in 0..<5 where !stored {
                let loads = LoadWatch()
                store.navigationDelegate = loads
                store.loadHTMLString(
                    "<script>localStorage.setItem('seen', 'yes')</script>", baseURL: URL(string: "https://\(site)/"))
                try await waitUntil("the page loaded") { loads.finished }
                stored = try await left()
            }
            #expect(stored)
            let forgotten = Answer<Bool>()
            Task { @MainActor in
                await ReadingConfiguration.forget()
                forgotten.value = true
            }
            try await waitUntil("the store forgot") { forgotten.value == true }
            #expect(try await !left())
            // Kept to here: a page closing while the store deletes can leave WebKit's answer unsent.
            withExtendedLifetime(store) {}
        }
        try await step("a view made ahead is handed out once, once its page has loaded, and the next is made in its place") {
            for kind in [SpareWebViews.Kind.reader, .editor] {
                let spares = SpareWebViews()
                #expect(spares.take(kind, as: WKWebView.self) == nil, "nothing is ready before it is made")
                spares.prepare(kind)
                try await waitUntil("a spare \(kind) ready") { spares.hasReady(kind) }
                let first = try #require(spares.take(kind, as: WKWebView.self))
                #expect(spares.take(kind, as: WKWebView.self) == nil, "a spare is never handed out twice")
                try await waitUntil("the next made") { spares.hasReady(kind) }
                let second = try #require(spares.take(kind, as: WKWebView.self))
                #expect(first.view !== second.view)
            }
        }
        try await step("a spare whose process ended is not handed out and another is made, and its page runs in the process already up") {
            let spares = SpareWebViews()
            spares.prepare(.reader)
            try await waitUntil("a spare ready") { spares.hasReady(.reader) }
            let dead = try #require(spares.readyView(.reader))
            let delegate = try #require(dead.navigationDelegate)
            delegate.webViewWebContentProcessDidTerminate?(dead)
            #expect(spares.take(.reader, as: WKWebView.self) == nil, "the ended spare is never handed out")
            try await waitUntil("another made") { spares.readyView(.reader).map { $0 !== dead } == true }
            spares.prepare(.editor)
            try await waitUntil("an editor spare ready") { spares.hasReady(.editor) }
            let spare = try #require(spares.take(.editor, as: WKWebView.self))
            @MainActor func process(_ webView: WKWebView) -> Int32? {
                guard webView.responds(to: NSSelectorFromString("_webProcessIdentifier")) else { return nil }
                return (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value
            }
            let before = try #require(process(spare.view))
            #expect(before > 0)
            try await load(spare.view, EditorPage.html(content: "<p>Hej</p>", allowRemote: false), allowRemote: false)
            #expect(process(spare.view) == before)
        }
        try await step("a spare's page fetches what its own rules allow: pictures when allowed, nothing else, and nothing without") {
            let seen = Mutex<[String]>([])
            let server = FakeHTTPServer { request in
                seen.withLock { $0.append(request.path) }
                return FakeHTTPResponse(status: 404)
            }
            let port = try await server.start()
            defer { server.stop() }
            let base = "http://127.0.0.1:\(port)"
            for allowRemote in [false, true] {
                let spares = SpareWebViews()
                spares.prepare(.editor)
                try await waitUntil("a spare ready") { spares.hasReady(.editor) }
                let spare = try #require(spares.take(.editor, as: WKWebView.self))
                seen.withLock { $0 = [] }
                let content = #"<p>Hej</p><img src="\#(base)/picture.png"><iframe src="\#(base)/frame"></iframe>"#
                try await load(spare.view, EditorPage.html(content: content, allowRemote: allowRemote), allowRemote: allowRemote)
                #expect(seen.withLock { $0 } == (allowRemote ? ["/picture.png"] : []))
            }
        }
        try await step("a message takes the spare and shows its own pictures, and those that come later go to the same handler") {
            let spares = SpareWebViews()
            spares.prepare(.reader)
            try await waitUntil("a spare ready") { spares.hasReady(.reader) }
            let png = try #require(Data(base64Encoded: Self.pixel))
            let picture = CIDPicture(type: "image/png", data: png)
            let reader = LockedWebView(
                html: "", source: UUID(), pictures: ["a@example.org": picture], allowRemote: false, dark: false,
                adaptsColors: true, height: .constant(0), onLink: { _ in }, onUnavailable: {}, spares: spares)
            let readerCoordinator = reader.makeCoordinator()
            let spareView = reader.made(readerCoordinator) { WKWebView(frame: .zero, configuration: $0) }
            #expect(spares.hasReady(.reader) == false, "the spare was taken")
            try await load(spareView, ReadingConfiguration.page(html: #"<img src="cid:a@example.org">"#, allowRemote: false), allowRemote: false)
            let width = try await spareView.callAsyncJavaScript(
                "const i = document.images[0]; if (!i.complete) await new Promise(done => { i.onload = done; i.onerror = done }); return i.naturalWidth",
                arguments: [:], in: nil, contentWorld: .page) as? Int
            #expect(width == 1)
            readerCoordinator.picturesCame(["a@example.org": picture, "b@example.org": picture], in: spareView)
            #expect(readerCoordinator.cids.pictures.keys.sorted() == ["a@example.org", "b@example.org"])
        }
    }

    /// `page` loaded into `webView` with the rule list of `allowRemote` on it, as every page is.
    private func load(_ webView: WKWebView, _ page: String, allowRemote: Bool) async throws {
        let loads = LoadWatch()
        webView.navigationDelegate = loads
        EditorConfiguration.load(webView, page: page, allowRemote: allowRemote) {}
        try await waitUntil("the page loaded") { loads.finished }
    }
}

@MainActor private final class Shown {
    var count = 0
    var height: CGFloat = 0
}

@MainActor private final class LoadWatch: NSObject, WKNavigationDelegate {
    var finished = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) { finished = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) { finished = true }
}

/// What an answer awaited in a task of its own brought, once it came.
@MainActor private final class Answer<Value> {
    var value: Value?
}
#endif
