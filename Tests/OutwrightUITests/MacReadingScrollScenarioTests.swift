// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Testing
import WebKit

@testable import OutwrightUI

/// The message pane on the Mac, with real pages in it: what scrolls, which keys scroll it and which
/// a field in the message keeps, where a click leaves the keys, and the table of keys itself.
@MainActor @Suite struct MacReadingScrollScenarioTests {
    static let newsletter = """
        <table width="100%" cellpadding="0" cellspacing="0"><tr><td align="center">
        <p>Add news@example.org to your contacts.</p>
        <table width="600" style="background:#eee"><tr><td style="padding:24px">
        <h1>It's time to save</h1>
        \(String(repeating: "<p>Claim your discount today with the coupon code. Available for a limited time only.</p>", count: 80))
        </td></tr></table></td></tr></table>
        """

    static let fields = #"<img name="activeElement"><form name="f"><input name="tagName"></form>"#
        + #"<textarea id="field"></textarea><input id="line"><input type="checkbox" id="box">"#

    static let deepFocus = """
        (() => { let e = document.activeElement; while (e && e.shadowRoot && e.shadowRoot.activeElement) e = e.shadowRoot.activeElement; return e ? e.localName : null; })()
        """

    @MainActor private struct Pane {
        let window: NSWindow
        let page: LockedPageView
        let scroll: NSScrollView
        let world: MailWorld
        let model: ThreadModel
        let message: String

        var offset: CGFloat { scroll.contentView.bounds.origin.y }
        var total: CGFloat { scroll.documentView?.frame.height ?? 0 }
    }

    private func pane(
        _ html: String = newsletter, earlier: Int = 0, to: String? = nil, ownWindow: Bool = false,
        height: CGFloat = 600, details: Bool = false
    ) async throws -> Pane {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            for index in 0..<earlier {
                _ = await mail.add(account, subject: "Early deal \(index)", thread: "deal")
            }
            id = await mail.add(account, subject: "Early deal", thread: "deal", to: to)
            await mail.setBody(id, FakeMailEngine.Body(text: "Deal", html: html))
        }
        let model = ThreadModel(app: world.app, message: id)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: height), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MessageView(
            app: world.app, model: model, isListHidden: ownWindow ? nil : .constant(false), ownWindow: ownWindow,
            inMacPane: !ownWindow))
        try await waitUntil("the body laid out") {
            (find(LockedPageView.self, in: window.contentView)?.frame.height ?? 0) > 1000
        }
        let shown = try #require(find(LockedPageView.self, in: window.contentView))
        // The page's answer about its focus is waited for longer than a test waits: no clock decides
        // whether a key is the page's, and a page that never answers fails the test's wait.
        shown.answerPatience = waitLimit * 2
        let scroll = try #require(shown.enclosingScrollView)
        if details {
            let before = scroll.frame.height
            model.toggleDetails(id)
            try await waitUntil("the details shown") {
                window.contentView?.layoutSubtreeIfNeeded()
                return scroll.frame.height < before
            }
        }
        return Pane(window: window, page: shown, scroll: scroll, world: world, model: model, message: id)
    }

    /// Whether, once the reply is laid out (the pane has grown past `total`, every page in it
    /// measured) and what the pane does about it has run, the page is within 2 points of `place`
    /// (its bottom in the window).
    private func settles(_ pane: Pane, at place: CGFloat, after total: CGFloat) async throws -> Bool {
        try await waitUntil("the reply laid out") {
            pane.window.contentView?.layoutSubtreeIfNeeded()
            return pane.total > total + 1
                && all(LockedPageView.self, in: pane.window.contentView).allSatisfy { $0.frame.height > 1 }
        }
        try await runLoopTurned()
        pane.window.contentView?.layoutSubtreeIfNeeded()
        return abs(pane.page.convert(pane.page.bounds, to: nil).maxY - place) <= 2
    }

    /// Where the pane's scrolling part starts, from the window's top.
    private func scrollTop(_ pane: Pane) -> CGFloat {
        let frame = pane.scroll.convert(pane.scroll.bounds, to: nil)
        return (pane.window.contentView?.bounds.height ?? 0) - frame.maxY
    }

    /// One message, as Outlook shows it: the subject and the message's header stay above, and only
    /// its body scrolls.
    private func plainPane() async throws -> (window: NSWindow, scroll: NSScrollView) {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            id = await mail.add(account, subject: "Minutes")
            await mail.setBody(id, FakeMailEngine.Body(
                text: (1...300).map { "Line \($0) of the minutes." }.joined(separator: "\n")))
        }
        let model = ThreadModel(app: world.app, message: id)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MessageView(
            app: world.app, model: model, isListHidden: .constant(false), inMacPane: true))
        let tallest = {
            self.all(NSScrollView.self, in: window.contentView)
                .max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
        }
        try await waitUntil("the text laid out") { (tallest()?.documentView?.frame.height ?? 0) > 2_000 }
        return (window, try #require(tallest()))
    }

    /// A click anywhere in the pane makes the scrolling keys its own, for a plain-text message too,
    /// until the focus moves elsewhere.

    @Test(.scenario) func readingAConversation() async throws {
        let pane = try await pane(earlier: 2)
        defer { pane.window.close() }

        try await step("a conversation's headers scroll with its body, and the pane keeps its height while it scrolls") {
            #expect(pane.total > pane.page.frame.height + 3 * 40, "every message's header scrolls")
            #expect(pane.total < pane.page.frame.height + 400, "the pane is the headers and the body, no more")
            let start = pane.total
            var seen: Set<CGFloat> = [start]
            for step in 1...10 {
                pane.scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step * 8)))
                pane.scroll.reflectScrolledClipView(pane.scroll.contentView)
                try await runLoopTurned()
                seen.insert(pane.total)
            }
            #expect(seen == [start])
            pane.scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
            pane.scroll.reflectScrolledClipView(pane.scroll.contentView)
        }
        try await step("the keys scroll the pane: a page, a line, the end, the top, and Space with and without Shift") {
            let visible = pane.scroll.contentView.bounds.height
            try await press(pane, key(121, window: pane.window))
            let paged = pane.offset
            #expect(paged > visible / 2 && paged <= visible)
            try await press(pane, key(125, window: pane.window))
            #expect(pane.offset > paged)
            try await press(pane, key(119, window: pane.window))
            #expect(abs(pane.offset - (pane.total - visible)) < 1)
            try await press(pane, key(116, window: pane.window))
            #expect(pane.offset < pane.total - visible)
            try await press(pane, key(115, window: pane.window))
            #expect(pane.offset == 0)
            try await press(pane, key(49, characters: " ", window: pane.window))
            #expect(pane.offset > visible / 2)
            try await press(pane, key(49, characters: " ", flags: .shift, window: pane.window))
            #expect(pane.offset == 0)
        }
        try await step("a reply leaves the message being read as it was, with the same page in the same pane") {
            pane.scroll.contentView.scroll(to: NSPoint(x: 0, y: 500))
            pane.scroll.reflectScrolledClipView(pane.scroll.contentView)
            pane.window.contentView?.layoutSubtreeIfNeeded()
            let before = pane.page.convert(pane.page.bounds, to: nil).maxY
            let reply = await pane.world.mail.add(
                try #require(await pane.world.mail.accounts.first?.id), subject: "Re: Early deal", thread: "deal")
            let total = pane.total
            await pane.model.follow(reply)
            #expect(try await settles(pane, at: before, after: total), "the place read to stays on screen")
            #expect(find(LockedPageView.self, in: pane.window.contentView) === pane.page)
            #expect(pane.page.enclosingScrollView === pane.scroll)
        }
    }

    @Test(.scenario) func aMessageWithFieldsInIt() async throws {
        let pane = try await pane(Self.fields + Self.newsletter)
        defer { pane.window.close() }
        func focus(_ id: String) async throws {
            _ = try await pane.page.evaluateJavaScript(#"document.getElementById("\#(id)").focus()"#)
            pane.window.makeFirstResponder(pane.page)
        }
        func value(_ script: String) async throws -> Any? { try await pane.page.evaluateJavaScript(script) }

        try await step("a field in the message keeps its keys, a message cannot hide its field from the pane, and settle returns once they are handled") {
            try await focus("field")
            for (code, character) in [(UInt16(0), "a"), (49, " "), (11, "b"), (49, " ")] {
                pane.window.sendEvent(try key(code, characters: character, window: pane.window))
            }
            try await settled(pane.page)
            #expect(try await value(#"document.getElementById("field").value"#) as? String == "a b ")
            #expect(pane.offset == 0)
        }
        try await step("Page Down scrolls from a field, and a checkbox takes the space but leaves the arrows") {
            try await focus("line")
            try await press(pane, key(121, window: pane.window))
            #expect(pane.offset > 100)
            pane.scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
            pane.scroll.reflectScrolledClipView(pane.scroll.contentView)
            try await focus("box")
            pane.window.sendEvent(try key(49, characters: " ", window: pane.window))
            pane.window.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: pane.window.windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
            try await settled(pane.page)
            #expect(try await value(#"document.getElementById("box").checked"#) as? Bool == true)
            #expect(pane.offset == 0)
            try await press(pane, key(125, window: pane.window))
            #expect(pane.offset > 0)
        }
        try await step("WebKit focuses an autofocus field here, the page takes autofocus off before it is shown, and a template's column group focuses nothing") {
            let raw = LockedPageView(
                frame: CGRect(x: 0, y: 0, width: 400, height: 300),
                configuration: ReadingConfiguration.make(allowRemote: false, cidHandler: CIDSchemeHandler(pictures: [:])))
            pane.window.contentView?.addSubview(raw)
            let navigation = Loaded()
            raw.navigationDelegate = navigation
            raw.loadHTMLString(#"<input autofocus><p>x</p>"#, baseURL: nil)
            try await waitUntil("the page loaded") { navigation.done }
            pane.window.makeFirstResponder(raw)
            try await runLoopTurned()
            #expect(try await raw.evaluateJavaScript("document.activeElement.localName") as? String == "input")
            navigation.done = false
            raw.loadHTMLString(
                #"<div><input autofocus><p><input id="inner" autofocus></p></div>"#
                    + #"<div id="host"><template shadowrootmode="open"><input autofocus></template></div>"#, baseURL: nil)
            try await waitUntil("the page loaded again") { navigation.done }
            #expect(try await raw.evaluateJavaScript(ReadingConfiguration.unfocusScript) as? Int == 3)
            pane.window.makeFirstResponder(raw)
            try await runLoopTurned()
            #expect(try await raw.evaluateJavaScript(Self.deepFocus) as? String != "input")
            #expect(try await raw.evaluateJavaScript(#"document.getElementById("inner") !== null"#) as? Bool == true)
            raw.removeFromSuperview()
        }
        try await step("a field the message focused itself leaves the keys to the pane, and one in a template column group takes nothing") {
            let autofocus = try await self.pane(#"<input autofocus>"# + Self.newsletter)
            defer { autofocus.window.close() }
            autofocus.window.makeFirstResponder(autofocus.page)
            try await press(autofocus, key(49, characters: " ", window: autofocus.window))
            #expect(autofocus.offset > 100)
            let template = try await self.pane(#"<template><col><title></template><input autofocus>"# + Self.newsletter)
            defer { template.window.close() }
            template.window.makeFirstResponder(template.page)
            try await runLoopTurned()
            #expect(try await template.page.evaluateJavaScript("document.activeElement.localName") as? String != "input")
        }
        try await step("settle returns when the page leaves its window while it is kept busy") {
            let busy = try await self.pane(#"<textarea id="field"></textarea>"# + Self.newsletter)
            defer { busy.window.close() }
            _ = try await busy.page.evaluateJavaScript(#"document.getElementById("field").focus()"#)
            busy.window.makeFirstResponder(busy.page)
            keepBusy(busy.page)
            busy.window.sendEvent(try key(49, characters: " ", window: busy.window))
            var returned = false
            Task { @MainActor in
                await busy.page.settle()
                returned = true
            }
            try await waitUntil("settle waiting for the page") { busy.page.isSettling }
            busy.page.removeFromSuperview()
            try await waitUntil("settle returned once the page left its window") { returned }
        }
    }

    @Test(.scenario) func thePaneAndWhereTheKeysGo() async throws {
        try await step("one message scrolls only its body under its header, in its own window it ends clear of the action bar, and a tall header leaves the body room") {
            let single = try await pane()
            defer { single.window.close() }
            #expect(single.total < single.page.frame.height + 80, "the body, nothing above it")
            #expect(scrollTop(single) > 80, "the subject and the header stand above it")
            let own = try await pane(ownWindow: true)
            defer { own.window.close() }
            let bottom = own.page.convert(own.page.bounds, to: own.scroll.documentView).maxY
            #expect(own.total - bottom >= 90)
            let many = (1...40).map { "person\($0)@example.org" }.joined(separator: ", ")
            let tall = try await pane(to: many, height: 420, details: true)
            defer { tall.window.close() }
            #expect(tall.scroll.frame.height >= 140)
        }
        let (window, scroll) = try await plainPane()
        defer { window.close() }
        func click(at point: NSPoint) throws {
            NSApp.sendEvent(try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            NSApp.sendEvent(try #require(NSEvent.mouseEvent(
                with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
        }

        try await step("a click in the pane lets the keys scroll it until the focus moves on") {
            let inBody = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            let search = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
            window.contentView?.addSubview(search)
            window.makeFirstResponder(search)
            NSApp.sendEvent(try key(121, window: window))
            #expect(scroll.contentView.bounds.origin.y == 0)
            try click(at: inBody)
            try await runLoopTurned()
            NSApp.sendEvent(try key(121, window: window))
            let paged = scroll.contentView.bounds.origin.y
            #expect(paged > 100)
            let list = Focusable()
            window.contentView?.addSubview(list)
            let before = window.firstResponder
            window.makeFirstResponder(list)
            NSApp.sendEvent(try key(121, window: window))
            #expect(scroll.contentView.bounds.origin.y == paged)
            window.makeFirstResponder(before)
            NSApp.sendEvent(try key(121, window: window))
            #expect(scroll.contentView.bounds.origin.y == paged)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        try await step("a field in the pane keeps the focus a click gives it, also from inside it, but not from over its hidden part") {
            let comment = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
            scroll.documentView?.addSubview(comment)
            try click(at: comment.convert(NSPoint(x: 10, y: 10), to: nil))
            window.makeFirstResponder(comment)
            try await runLoopTurned()
            #expect((window.firstResponder as? NSTextView)?.delegate === comment)
            try click(at: comment.convert(NSPoint(x: 10, y: 10), to: nil))
            try await runLoopTurned()
            #expect((window.firstResponder as? NSTextView)?.delegate === comment)
            let fieldTop = comment.convert(NSPoint(x: 0, y: comment.isFlipped ? 0 : 60), to: scroll.documentView)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: fieldTop.y + 30))
            scroll.reflectScrolledClipView(scroll.contentView)
            let hidden = comment.convert(NSPoint(x: 10, y: comment.isFlipped ? 5 : 55), to: nil)
            try #require(!scroll.convert(scroll.bounds, to: nil).contains(hidden), "the point is over the field's hidden part")
            try #require((window.firstResponder as? NSTextView)?.delegate === comment, "the field has the focus")
            try click(at: hidden)
            try await runLoopTurned()
            #expect((window.firstResponder as? NSTextView)?.delegate !== comment)
            comment.removeFromSuperview()
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        try await step("the pane keeps the keys when what had them goes") {
            weak var gone: Focusable?
            try autoreleasepool {
                let page = Focusable(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
                gone = page
                scroll.documentView?.addSubview(page)
                try click(at: page.convert(NSPoint(x: 10, y: 10), to: nil))
                window.makeFirstResponder(page)
            }
            try await runLoopTurned()
            autoreleasepool {
                gone?.removeFromSuperview()
                window.makeFirstResponder(nil)
            }
            try await runLoopTurned()
            try #require(gone == nil, "the page is freed, as in the app")
            NSApp.sendEvent(try key(121, window: window))
            #expect(scroll.contentView.bounds.origin.y > 100)
        }
        try await step("which keys a field uses, which keys scroll, and where a key leaves the pane") {
            #expect(PaneScrollKey.space(shifted: false).fieldsUseIt && PaneScrollKey.lineDown.fieldsUseIt)
            #expect(!PaneScrollKey.pageDown.fieldsUseIt && !PaneScrollKey.bottom.fieldsUseIt)
            #expect(PageFocus.field.takes(.lineUp) && !PageFocus.field.takes(.pageUp))
            #expect(PageFocus.button.takes(.space(shifted: false)) && !PageFocus.button.takes(.lineDown))
            #expect(!PageFocus.none.takes(.space(shifted: false)))
            #expect(PaneScrollKey(keyCode: 121, modifiers: []) == .pageDown && PaneScrollKey(keyCode: 116, modifiers: []) == .pageUp)
            #expect(PaneScrollKey(keyCode: 49, modifiers: []) == .space(shifted: false))
            #expect(PaneScrollKey(keyCode: 49, modifiers: .shift) == .space(shifted: true))
            #expect(PaneScrollKey(keyCode: 125, modifiers: .function) == .lineDown && PaneScrollKey(keyCode: 126, modifiers: []) == .lineUp)
            #expect(PaneScrollKey(keyCode: 119, modifiers: []) == .bottom && PaneScrollKey(keyCode: 115, modifiers: []) == .top)
            for refused: (UInt16, NSEvent.ModifierFlags) in [(125, .shift), (121, .command), (49, .control), (126, .option), (0, [])] {
                #expect(PaneScrollKey(keyCode: refused.0, modifiers: refused.1) == nil)
            }
            #expect(PaneScrollKey.space(shifted: false).offset(from: 0, visible: 500, total: 2_000) == 460)
            #expect(PaneScrollKey.space(shifted: true).offset(from: 460, visible: 500, total: 2_000) == 0)
            #expect(PaneScrollKey.pageDown.offset(from: 1_400, visible: 500, total: 2_000) == 1_500)
            #expect(PaneScrollKey.lineUp.offset(from: 10, visible: 500, total: 2_000) == 0)
            #expect(PaneScrollKey.bottom.offset(from: 0, visible: 500, total: 300) == 0)
            #expect(PaneScrollKey.top.offset(from: 900, visible: 500, total: 2_000, insets: (28, 0)) == -28)
            #expect(PaneScrollKey.bottom.offset(from: 0, visible: 500, total: 2_000, insets: (28, 20)) == 1_520)
        }
    }

    private func settled(_ page: LockedPageView, fileID: String = #fileID, line: Int = #line) async throws {
        var done = false
        Task { @MainActor in
            await page.settle()
            done = true
        }
        try await waitUntil("the page handling its keys", fileID: fileID, line: line) { done }
    }

    /// Starts a script that never ends, without waiting for it: the page answers nothing after it.
    private func keepBusy(_ page: LockedPageView) {
        page.evaluateJavaScript("for (;;) {}", completionHandler: nil)
    }

    private func press(_ pane: Pane, _ event: NSEvent) async throws {
        pane.window.makeFirstResponder(pane.page)
        pane.window.sendEvent(event)
        try await settled(pane.page)
    }

    private func key(
        _ code: UInt16, characters: String = "", flags: NSEvent.ModifierFlags = [], window: NSWindow? = nil
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let match = view as? T { return match }
        return view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }
}
/// A view that takes the focus, as the list does.
private final class Focusable: NSView {
    override var acceptsFirstResponder: Bool { true }
}

/// Says when a page has loaded.
@MainActor private final class Loaded: NSObject, WKNavigationDelegate {
    var done = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        done = true
    }
}
#endif
