// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import SwiftUI
import Testing
import WebKit

@testable import OutwrightUI

/// The message's HTML in the locked web view, on the phone and on the Mac alike.
@MainActor @Suite struct LockedWebViewTests {
    private let blank = URL(string: "about:blank")
    private let link = URL(string: "https://example.org/offer")

    /// Our own page loads once, and only while a load is due.
    @Test func ourOwnPageLoadsOnceWhileALoadIsDue() {
        #expect(ReadingNavigation.decide(url: blank, isOther: true, isMainFrame: true, linkActivated: false,
            allowsLoad: true) == .load)
        #expect(ReadingNavigation.decide(url: blank, isOther: true, isMainFrame: true, linkActivated: false,
            allowsLoad: false) == .cancel)
        #expect(ReadingNavigation.decide(url: blank, isOther: true, isMainFrame: false, linkActivated: false,
            allowsLoad: true) == .cancel, "a frame never loads")
    }

    /// A clicked link goes to the owner and loads nothing; anything else (a redirect, a form, a
    /// refresh) is cancelled.
    @Test func aClickedLinkGoesToTheOwnerAndEverythingElseIsCancelled() throws {
        let link = try #require(link)
        #expect(ReadingNavigation.decide(url: link, isOther: false, isMainFrame: true, linkActivated: true,
            allowsLoad: true) == .link(link))
        #expect(ReadingNavigation.decide(url: link, isOther: true, isMainFrame: true, linkActivated: false,
            allowsLoad: true) == .cancel)
        #expect(ReadingNavigation.decide(url: nil, isOther: false, isMainFrame: true, linkActivated: true,
            allowsLoad: true) == .cancel)
    }

    #if os(macOS)
    /// The height `html` took in the Mac's view, or nil when it never showed.
    private func shownHeight(_ html: String) async throws -> CGFloat? {
        try await shown(html)?.height
    }

    /// The Mac's view showing `html` at 400 points wide, as the reading pane does: 1 point tall
    /// until shown. Answers the view and the height it took, or nil when it never showed.
    private func shown(_ html: String) async throws -> (view: LockedPageView, height: CGFloat)? {
        let height = Box(0)
        let shown = Flag()
        let coordinator = LockedWebView.Coordinator(
            height: Binding(get: { height.value }, set: { height.value = $0 }), onLink: { _ in },
            onShown: { _ in shown.value = true }, onUnavailable: {})
        let webView = LockedPageView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 1),
            configuration: ReadingConfiguration.make(allowRemote: false, cidHandler: CIDSchemeHandler(pictures: [:])))
        webView.navigationDelegate = coordinator
        coordinator.allowsLoad = true
        webView.loadHTMLString(ReadingConfiguration.page(html: html, allowRemote: false), baseURL: nil)
        try await waitUntil("the page shown") { shown.value }
        return (webView, height.value)
    }

    /// Pages that ask for the focus, each with an open shadow root whose content must stay.
    nonisolated static let askingPages: [String] = {
        let host = #"<div id="host"><template shadowrootmode="open"><b>kept</b></template></div>"#
        let link = #"<svg><a href="https://example.org/" autofocus><text y="20">x</text></a></svg>"#
        return [
            #"<input autofocus><div id="host" autofocus><template shadowrootmode="open"><b>kept</b></template></div>"#,
            host + link,
            host + "<p>" + link + "</p>",
            host + #"<body tabindex="0" autofocus contenteditable><input autofocus></body>"#,
            host + #"<body contenteditable tabindex="0"><p>Asks nothing, still not to be written in</p></body>"#,
            #"<html contenteditable tabindex="0">"# + host + "<p>Lends the page its attributes</p></html>",
            host + #"<style>html, body { -webkit-user-modify: read-write !important }</style><p>Editable by style</p>"#,
            host + #"<style>span { display: none !important }</style>"# + link,
            #"<div id="host"><template shadowrootmode="open"><b>kept</b><p contenteditable>In a root</p></template></div>"#
                + #"<div contenteditable>By attribute</div>"#,
        ]
    }()

    /// Once a page has loaded, the view takes `autofocus` off what still carries it before it shows
    /// the page: HTML that never went through the rewrite focuses nothing when the view takes the
    /// focus, a shadow root's content stays, the page is not to be written in, and an SVG held off is
    /// still drawn.
    @Test(arguments: askingPages)
    func aLoadedPageHasNothingToFocus(html: String) async throws {
        let shown = Flag()
        let height = Box(0)
        let coordinator = LockedWebView.Coordinator(
            height: Binding(get: { height.value }, set: { height.value = $0 }), onLink: { _ in },
            onShown: { _ in shown.value = true }, onUnavailable: {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let webView = LockedPageView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 300),
            configuration: ReadingConfiguration.make(allowRemote: false, cidHandler: CIDSchemeHandler(pictures: [:])))
        window.contentView?.addSubview(webView)
        webView.navigationDelegate = coordinator
        coordinator.allowsLoad = true
        webView.loadHTMLString(html, baseURL: nil)
        try await waitUntil("the page shown") { shown.value }
        window.makeFirstResponder(webView)
        try await runLoopTurned()
        let focused = try await webView.evaluateJavaScript(Self.deepFocus) as? String
        #expect(focused == "body", "\(html)")
        let editable = try await webView.evaluateJavaScript("""
            (() => {
              const all = (root) => [...root.querySelectorAll("*")].flatMap((e) => [e, ...(e.shadowRoot ? all(e.shadowRoot) : [])]);
              return all(document).some((element) => element.isContentEditable);
            })()
            """) as? Bool
        #expect(editable == false, "a message's body is read, not written")
        let tabStop = try await webView.evaluateJavaScript(
            "document.body.tabIndex >= 0 || document.documentElement.tabIndex >= 0") as? Bool
        #expect(tabStop == false, "the body is no stop for the focus")
        let drawn = try await webView.evaluateJavaScript(
            #"[...document.querySelectorAll("svg")].every((svg) => svg.getBoundingClientRect().height > 0)"#) as? Bool
        #expect(drawn == true, "a held-off SVG is still drawn")
        let kept = try await webView.evaluateJavaScript(
            #"document.getElementById("host").shadowRoot?.textContent ?? """#) as? String
        #expect(kept?.hasPrefix("kept") == true)
        window.close()
    }

    /// The page's focused element, looking into open shadow roots, by its tag name.
    static let deepFocus = """
        (() => { let e = document.activeElement; while (e && e.shadowRoot && e.shadowRoot.activeElement) e = e.shadowRoot.activeElement; return e ? e.localName : null; })()
        """

    /// In a window on screen, where WebKit may focus the field before the page has loaded whole, a
    /// page still has nothing focused once shown: not a field, not one in a shadow root, not an SVG
    /// link; and a message whose body asked for the focus stays readable (not inert).
    @Test func onScreenALoadedPageHasNothingFocused() async throws {
        let shown = Flag()
        let height = Box(0)
        let coordinator = LockedWebView.Coordinator(
            height: Binding(get: { height.value }, set: { height.value = $0 }), onLink: { _ in },
            onShown: { _ in shown.value = true }, onUnavailable: {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let webView = LockedPageView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 300),
            configuration: ReadingConfiguration.make(allowRemote: false, cidHandler: CIDSchemeHandler(pictures: [:])))
        window.contentView?.addSubview(webView)
        window.orderFront(nil)
        // The control: in this window WebKit does focus a field that asks, without the app's pass.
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
        window.makeFirstResponder(webView)
        webView.navigationDelegate = coordinator
        coordinator.allowsLoad = true
        for html in [
            #"<input autofocus><p>x</p>"#,
            #"<div id="h"><template shadowrootmode="open"><input autofocus></template></div>"#,
            #"<svg><a href="https://example.org/" autofocus><text y="20">x</text></a></svg>"#,
        ] {
            shown.value = false
            coordinator.allowsLoad = true
            webView.loadHTMLString(html, baseURL: nil)
            try await waitUntil("the page shown") { shown.value }
            try await runLoopTurned()
            let focused = try await webView.evaluateJavaScript(Self.deepFocus) as? String
            #expect(focused == "body", "\(html)")
        }
        shown.value = false
        coordinator.allowsLoad = true
        webView.loadHTMLString(#"<body autofocus><p>Readable</p></body>"#, baseURL: nil)
        try await waitUntil("the page shown") { shown.value }
        let inert = try await webView.evaluateJavaScript("document.body.inert") as? Bool
        #expect(inert == false)
        window.close()
    }

    /// A message's `cid:` pictures that come after its text is shown go into the page shown: the same
    /// web view, nothing loaded again.
    @Test func testPicturesThatComeLaterShowInTheSamePage() async throws {
        let shown = Flag()
        let height = Box(0)
        let coordinator = LockedWebView.Coordinator(
            height: Binding(get: { height.value }, set: { height.value = $0 }), onLink: { _ in },
            onShown: { _ in shown.value = true }, onUnavailable: {})
        let webView = LockedPageView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 300),
            configuration: ReadingConfiguration.make(allowRemote: false, cidHandler: coordinator.cids))
        webView.navigationDelegate = coordinator
        coordinator.allowsLoad = true
        let html = #"<p>Text</p><img id="logo" src="cid:logo@example.org">"#
        webView.loadHTMLString(ReadingConfiguration.page(html: html, allowRemote: false), baseURL: nil)
        try await waitUntil("the page shown") { shown.value }
        let width = #"document.getElementById("logo").naturalWidth"#
        #expect(try await webView.evaluateJavaScript(width) as? Int == 0, "no picture yet")
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="))
        shown.value = false
        coordinator.picturesCame(
            [CIDSchemeHandler.normalize("logo@example.org"): CIDPicture(type: "image/png", data: png)], in: webView)
        var drawn = 0
        try await waitUntilAsync("the picture drawn") {
            drawn = (try? await webView.evaluateJavaScript(width)) as? Int ?? 0
            return drawn != 0
        }
        #expect(drawn == 1, "the picture shows in the page")
        #expect(!shown.value, "the page was not loaded again")
    }

    /// However many elements carry `autofocus`, none keeps it: sixty-five before a field leave the
    /// field nothing to take the focus with.
    @Test func manyAutofocusElementsFocusNothing() async throws {
        let shown = Flag()
        let height = Box(0)
        let coordinator = LockedWebView.Coordinator(
            height: Binding(get: { height.value }, set: { height.value = $0 }), onLink: { _ in },
            onShown: { _ in shown.value = true }, onUnavailable: {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let webView = LockedPageView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 300),
            configuration: ReadingConfiguration.make(allowRemote: false, cidHandler: CIDSchemeHandler(pictures: [:])))
        window.contentView?.addSubview(webView)
        webView.navigationDelegate = coordinator
        coordinator.allowsLoad = true
        webView.loadHTMLString(String(repeating: "<div autofocus>x</div>", count: 65) + "<input autofocus>", baseURL: nil)
        try await waitUntil("the page shown") { shown.value }
        window.makeFirstResponder(webView)
        try await runLoopTurned()
        let focused = try await webView.evaluateJavaScript("document.activeElement.localName") as? String
        #expect(focused != "input")
        window.close()
    }

    /// On the Mac the body takes the page's height, so a long message shows whole in the pane that
    /// scrolls.
    @Test func onTheMacTheBodyTakesThePagesHeight() async throws {
        let height = try #require(try await shownHeight(#"<div style="height:900px">Long</div>"#))
        #expect(height >= 900 && height < 1000)
    }

    /// A newsletter that sizes its page to the window (`height:100%`) still shows whole: its content
    /// is measured, not the window it sets out to fill.
    @Test func aPageSizedToItsWindowShowsWhole() async throws {
        let html = #"<style>html, body { height:100% }</style><div style="height:900px">Long</div>"#
        let height = try #require(try await shownHeight(html))
        #expect(height >= 900 && height < 1000)
    }

    /// The page shown at the height it took, `width` points wide: how far its content reaches below
    /// what can be seen of it, and whether it can scroll up and down itself, or sideways.
    private func atItsHeight(_ html: String, width: CGFloat = 400) async throws -> PageAtItsHeight? {
        guard let (view, height) = try await shown(html) else { return nil }
        view.onHeight = nil
        view.setFrameSize(NSSize(width: width, height: height))
        try await waitUntilAsync("the page at its new size") {
            (try? await view.evaluateJavaScript("[innerWidth, innerHeight]")) as? [Int] == [Int(width), Int(height)]
        }
        let script = """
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
            """
        let value = try await view.evaluateJavaScript(script)
        let numbers = try #require(value as? [NSNumber])
        try #require(numbers.count == 3)
        return PageAtItsHeight(
            below: numbers[0].doubleValue, scrollsUpAndDown: numbers[1].boolValue, scrollsSideways: numbers[2].boolValue)
    }

    /// Shown at the height it took, no message has anything below its view or scrolls up and down
    /// itself: the wheel moves the pane from the start. Not a long one, one sized to its window,
    /// one with space around its body, nor one whose own CSS asks to scroll.
    @Test(arguments: [
        #"<div style="height:900px">Long</div>"#,
        #"<style>html, body { height:100% }</style><div style="height:900px">Long</div>"#,
        #"<style>html { padding-bottom: 200px } body { margin: 0 0 400px }</style><div style="height:900px">L</div>"#,
        #"<style>html, body { height:100%; overflow:auto !important }</style><div style="height:900px">L</div>"#,
    ])
    func noMessageScrollsItself(html: String) async throws {
        let page = try #require(try await atItsHeight(html))
        #expect(page.below <= 0)
        #expect(!page.scrollsUpAndDown)
    }

    /// A message wider than the pane can still be scrolled sideways to its right edge, and nothing
    /// of it is out of sight below.
    @Test func aWideMessageScrollsSideways() async throws {
        let page = try #require(try await atItsHeight(#"<div style="width:900px; height:300px">Wide</div>"#))
        #expect(page.scrollsSideways)
        #expect(page.below <= 0)
        #expect(!page.scrollsUpAndDown)
    }

    /// Space the message's own CSS puts around its body counts too, so the page has nothing left to
    /// scroll of its own and the wheel moves the pane from the start.
    @Test func spaceAroundTheBodyCounts() async throws {
        let html = #"<style>body { margin: 0 0 400px }</style><div style="height:900px">Long</div>"#
        let height = try #require(try await shownHeight(html))
        #expect(height >= 1300 && height < 1400)
    }

    /// Measured again at a new width, as tall as it is shown, the space around the body still counts.
    @Test func spaceAroundTheBodyCountsAtANewWidth() async throws {
        let html = #"<style>html { padding-bottom: 200px } body { margin: 0 0 400px }</style>"#
            + #"<div style="height:900px">Long</div>"#
        let (view, first) = try #require(try await shown(html))
        #expect(first >= 1500 && first < 1600)
        let height = Box(0)
        view.onHeight = { height.value = $0 }
        view.setFrameSize(NSSize(width: 500, height: first))
        try await waitUntil("measured again") { height.value != 0 }
        #expect(height.value >= 1500 && height.value < 1600)
    }

    /// A short message is as tall as its text, not the pane.
    @Test func aShortMessageIsShort() async throws {
        let height = try #require(try await shownHeight("Hello"))
        #expect(height < 100)
    }

    /// The Mac's right-click menu keeps copying and looking up; opening, downloading and sharing
    /// would fetch or open what the owner has not seen the address of, and they are gone.
    @Test func theMenuKeepsOnlyCopyingAndLookingUp() {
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
    #endif
}

private struct PageAtItsHeight {
    let below: Double
    let scrollsUpAndDown: Bool
    let scrollsSideways: Bool
}

@MainActor private final class Flag {
    var value = false
}

@MainActor private final class Box {
    var value: CGFloat
    init(_ value: CGFloat) { self.value = value }
}
