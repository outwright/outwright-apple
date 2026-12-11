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

/// The Mac's reading pane scrolled over a long HTML message, by the wheel and by the keys.
@MainActor @Suite struct MacReadingScrollTests {
    static let newsletter = """
        <table width="100%" cellpadding="0" cellspacing="0"><tr><td align="center">
        <p>Add news@example.org to your contacts.</p>
        <table width="600" style="background:#eee"><tr><td style="padding:24px">
        <h1>It's time to save</h1>
        \(String(repeating: "<p>Claim your discount today with the coupon code. Available for a limited time only.</p>", count: 80))
        </td></tr></table></td></tr></table>
        """

    /// The page's focused element, looking into open shadow roots, by its tag name.
    static let deepFocus = """
        (() => { let e = document.activeElement; while (e && e.shadowRoot && e.shadowRoot.activeElement) e = e.shadowRoot.activeElement; return e ? e.localName : null; })()
        """

    /// The pane showing a long HTML message, once its body is laid out.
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
    @Test func oneMessageScrollsOnlyItsBody() async throws {
        let pane = try await pane()
        #expect(pane.total < pane.page.frame.height + 80, "the body, nothing above it")
        #expect(scrollTop(pane) > 80, "the subject and the header stand above it")
        pane.window.close()
    }

    /// In a window of its own the action bar floats over the bottom: the body ends with room to
    /// scroll its end clear of it.
    @Test func aMessageInItsOwnWindowEndsClearOfTheActionBar() async throws {
        let pane = try await pane(ownWindow: true)
        let bottom = pane.page.convert(pane.page.bounds, to: pane.scroll.documentView).maxY
        #expect(pane.total - bottom >= 90)
        pane.window.close()
    }

    /// A header made tall (many recipients, the details opened) in a small window still leaves the
    /// body room to be read.
    @Test func aTallHeaderLeavesTheBodyRoom() async throws {
        let many = (1...40).map { "person\($0)@example.org" }.joined(separator: ", ")
        let pane = try await pane(to: many, height: 420, details: true)
        #expect(pane.scroll.frame.height >= 140)
        pane.window.close()
    }

    /// A reply joining the conversation leaves the message being read as it was: the same page, not
    /// one laid out again, and the place read to.
    @Test func aReplyLeavesTheMessageBeingReadAsItWas() async throws {
        let pane = try await pane()
        pane.scroll.contentView.scroll(to: NSPoint(x: 0, y: 500))
        pane.scroll.reflectScrolledClipView(pane.scroll.contentView)
        pane.window.contentView?.layoutSubtreeIfNeeded()
        let before = pane.page.convert(pane.page.bounds, to: nil).maxY
        let reply = await pane.world.mail.add(
            try #require(await pane.world.mail.accounts.first?.id), subject: "Re: Early deal", thread: "deal")
        let total = pane.total
        await pane.model.follow(reply)
        try #require(pane.model.items.count == 2)
        #expect(try await settles(pane, at: before, after: total), "the place read to stays on screen")
        let first = try #require(find(LockedPageView.self, in: pane.window.contentView))
        #expect(first === pane.page, "the page being read stays")
        #expect(pane.page.enclosingScrollView === pane.scroll)
        pane.window.close()
    }

    /// With a header taller than half the place (cut, scrolling itself), a reply joining still
    /// leaves the body where it was on screen.
    @Test func aReplyUnderATallHeaderLeavesTheBodyInPlace() async throws {
        let many = (1...40).map { "person\($0)@example.org" }.joined(separator: ", ")
        let pane = try await pane(to: many, height: 600, details: true)
        pane.window.contentView?.layoutSubtreeIfNeeded()
        let header = all(NSScrollView.self, in: pane.window.contentView).filter { $0 !== pane.scroll }
        try #require(header.contains { ($0.documentView?.frame.height ?? 0) > $0.frame.height + 1 }, "the header is cut")
        // Read to near the end, where the pane's end limits how far it can move.
        let end = pane.total - pane.scroll.contentView.bounds.height
        pane.scroll.contentView.scroll(to: NSPoint(x: 0, y: end - 50))
        pane.scroll.reflectScrolledClipView(pane.scroll.contentView)
        pane.window.contentView?.layoutSubtreeIfNeeded()
        let before = pane.page.convert(pane.page.bounds, to: nil).maxY
        let reply = await pane.world.mail.add(
            try #require(await pane.world.mail.accounts.first?.id), subject: "Re: Early deal", thread: "deal")
        let total = pane.total
        await pane.model.follow(reply)
        #expect(try await settles(pane, at: before, after: total))
        pane.window.close()
    }

    /// A conversation down to one message holds its header again, the body's page kept.
    @Test func aConversationDownToOneHoldsItsHeader() async throws {
        let pane = try await pane(earlier: 1)
        let earlier = try #require(pane.model.items.first { $0.id != pane.message }?.id)
        await pane.world.mail.remove(earlier)
        await pane.model.open()
        try #require(pane.model.items.count == 1)
        try await runLoopTurned()
        pane.window.contentView?.layoutSubtreeIfNeeded()
        #expect(find(LockedPageView.self, in: pane.window.contentView) === pane.page)
        #expect(scrollTop(pane) > 80, "the header is held above the body")
        pane.window.close()
    }

    /// In a conversation the messages scroll, each with its header.
    @Test func aConversationsHeadersScroll() async throws {
        let pane = try await pane(earlier: 2)
        #expect(pane.total > pane.page.frame.height + 3 * 40, "every message's header scrolls")
        pane.window.close()
    }

    /// The pane is exactly as tall as what it shows, wherever it is scrolled to: a height that
    /// changed on the way down made AppKit's scroll view jump back to the top under the wheel.
    @Test func thePaneKeepsItsHeightWhileScrolling() async throws {
        let pane = try await self.pane(earlier: 2)
        let start = pane.total
        #expect(start < pane.page.frame.height + 400, "the pane is the headers and the body, no more")
        var seen: Set<CGFloat> = [start]
        for step in 1...40 {
            pane.scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step * 8)))
            pane.scroll.reflectScrolledClipView(pane.scroll.contentView)
            try await runLoopTurned()
            seen.insert(pane.total)
        }
        #expect(seen == [start])
        pane.window.close()
    }

    /// With the message's body in focus, Page Down and Page Up move the pane a screen, the arrows a
    /// line, and End and Home to its ends.
    @Test func theKeysScrollThePane() async throws {
        let pane = try await pane()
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
        pane.window.close()
    }

    /// While a field of the message has the focus its keys are its: typing goes into it, in the order
    /// typed, and the pane stays.
    @Test func aFieldInTheMessageKeepsItsKeys() async throws {
        let pane = try await pane(#"<textarea id="field"></textarea>"# + Self.newsletter)
        _ = try await pane.page.evaluateJavaScript(#"document.getElementById("field").focus()"#)
        pane.window.makeFirstResponder(pane.page)
        for (code, character) in [(UInt16(0), "a"), (49, " "), (11, "b"), (49, " ")] {
            pane.window.sendEvent(try key(code, characters: character, window: pane.window))
        }
        try await settled(pane.page)
        let typed = try await pane.page.evaluateJavaScript(#"document.getElementById("field").value"#) as? String
        #expect(typed == "a b ")
        #expect(pane.offset == 0)
        pane.window.close()
    }

    /// Keys handed to the page are handled once `settle()` returns: a space typed in a field is in it.
    @Test func settleReturnsOnceTheKeysAreHandled() async throws {
        let pane = try await pane(#"<textarea id="field"></textarea>"# + Self.newsletter)
        _ = try await pane.page.evaluateJavaScript(#"document.getElementById("field").focus()"#)
        pane.window.makeFirstResponder(pane.page)
        pane.window.sendEvent(try key(49, characters: " ", window: pane.window))
        try await settled(pane.page)
        let typed = try await pane.page.evaluateJavaScript(#"document.getElementById("field").value"#) as? String
        #expect(typed == " ")
        pane.window.close()
    }

    /// A page taken out of its window lets those waiting in `settle()` go, though it never answers
    /// what has its focus: nothing more will be handled there.
    @Test func settleReturnsWhenThePageLeavesItsWindow() async throws {
        let pane = try await pane(#"<textarea id="field"></textarea>"# + Self.newsletter)
        _ = try await pane.page.evaluateJavaScript(#"document.getElementById("field").focus()"#)
        pane.window.makeFirstResponder(pane.page)
        // The page is kept busy from here on: it answers nothing more.
        keepBusy(pane.page)
        pane.window.sendEvent(try key(49, characters: " ", window: pane.window))
        var returned = false
        Task { @MainActor in
            await pane.page.settle()
            returned = true
        }
        try await waitUntil("settle waiting for the page") { pane.page.isSettling }
        pane.page.removeFromSuperview()
        try await waitUntil("settle returned once the page left its window") { returned }
        pane.window.close()
    }

    /// Page Down scrolls the pane from a field too: a field has no use for it.
    @Test func pageDownScrollsFromAField() async throws {
        let pane = try await pane(#"<input id="field">"# + Self.newsletter)
        _ = try await pane.page.evaluateJavaScript(#"document.getElementById("field").focus()"#)
        try await press(pane, key(121, window: pane.window))
        #expect(pane.offset > 100)
        pane.window.close()
    }

    /// A checkbox takes the space bar, which ticks it; the arrows still scroll the pane.
    @Test func aCheckboxTakesTheSpaceAndLeavesTheArrows() async throws {
        let pane = try await pane(#"<input type="checkbox" id="box">"# + Self.newsletter)
        _ = try await pane.page.evaluateJavaScript(#"document.getElementById("box").focus()"#)
        pane.window.makeFirstResponder(pane.page)
        pane.window.sendEvent(try key(49, characters: " ", window: pane.window))
        try await settled(pane.page)
        pane.window.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: pane.window.windowNumber,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
        try await settled(pane.page)
        let ticked = try await pane.page.evaluateJavaScript(#"document.getElementById("box").checked"#) as? Bool
        #expect(ticked == true)
        #expect(pane.offset == 0)
        try await press(pane, key(125, window: pane.window))
        #expect(pane.offset > 0)
        pane.window.close()
    }

    /// The space bar let go at once after it is pressed still ticks a checkbox: the key up waits
    /// behind the key down, which waits for the page to say what has its focus.
    @Test func aQuickSpaceStillTicksACheckbox() async throws {
        let pane = try await pane(#"<input type="checkbox" id="box">"# + Self.newsletter)
        _ = try await pane.page.evaluateJavaScript(#"document.getElementById("box").focus()"#)
        pane.window.makeFirstResponder(pane.page)
        pane.window.sendEvent(try key(49, characters: " ", window: pane.window))
        pane.window.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: pane.window.windowNumber,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
        try await settled(pane.page)
        let ticked = try await pane.page.evaluateJavaScript(#"document.getElementById("box").checked"#) as? Bool
        #expect(ticked == true)
        pane.window.close()
    }

    /// A message cannot hide its field from the pane by naming an element `activeElement`.
    @Test func aMessageCannotHideItsFieldFromThePane() async throws {
        let pane = try await pane(#"<img name="activeElement"><form name="f"><input name="tagName"></form>"#
            + #"<textarea id="field"></textarea>"# + Self.newsletter)
        _ = try await pane.page.evaluateJavaScript(#"document.getElementById("field").focus()"#)
        pane.window.makeFirstResponder(pane.page)
        pane.window.sendEvent(try key(49, characters: " ", window: pane.window))
        try await settled(pane.page)
        #expect(pane.offset == 0, "the space went to the field")
        pane.window.close()
    }

    /// WebKit does focus an `autofocus` field in a window like the test's: without the page's
    /// rewrite, the field has the focus once the view does. The control for the test after it.
    @Test func webKitFocusesAnAutofocusFieldHere() async throws {
        let pane = try await pane()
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
        let focused = try await raw.evaluateJavaScript("document.activeElement.localName") as? String
        #expect(focused == "input")
        pane.window.close()
    }

    /// A message whose column group in a template once fooled the page's rewrite focuses nothing.
    @Test func aTemplatesColumnGroupFocusesNothing() async throws {
        let pane = try await pane(#"<template><col><title></template><input autofocus>"# + Self.newsletter)
        pane.window.makeFirstResponder(pane.page)
        try await runLoopTurned()
        let focused = try await pane.page.evaluateJavaScript("document.activeElement.localName") as? String
        #expect(focused != "input")
        pane.window.close()
    }

    /// The page's own pass alone, on HTML the rewrite never saw: once it has run, the view taking the
    /// focus focuses no field, whatever markup carried `autofocus` (an open shadow root's too).
    @Test func thePageTakesAutofocusOffBeforeItIsShown() async throws {
        let pane = try await pane()
        let raw = LockedPageView(
            frame: CGRect(x: 0, y: 0, width: 400, height: 300),
            configuration: ReadingConfiguration.make(allowRemote: false, cidHandler: CIDSchemeHandler(pictures: [:])))
        pane.window.contentView?.addSubview(raw)
        let navigation = Loaded()
        raw.navigationDelegate = navigation
        raw.loadHTMLString(
            #"<div><input autofocus><p><input id="inner" autofocus></p></div>"#
                + #"<div id="host"><template shadowrootmode="open"><input autofocus></template></div>"#,
            baseURL: nil)
        try await waitUntil("the page loaded") { navigation.done }
        let taken = try await raw.evaluateJavaScript(ReadingConfiguration.unfocusScript) as? Int
        #expect(taken == 3)
        pane.window.makeFirstResponder(raw)
        try await runLoopTurned()
        let focused = try await raw.evaluateJavaScript(Self.deepFocus) as? String
        #expect(focused != "input")
        let inner = try await raw.evaluateJavaScript(#"document.getElementById("inner") !== null"#) as? Bool
        #expect(inner == true, "the page keeps its elements")
        pane.window.close()
    }

    /// A field the message would focus by itself (`autofocus`) does not take the keys: the space
    /// scrolls the pane until the owner clicks into a field.
    @Test func aFieldTheMessageFocusedItselfLeavesTheKeys() async throws {
        let pane = try await pane(#"<input autofocus>"# + Self.newsletter)
        pane.window.makeFirstResponder(pane.page)
        try await press(pane, key(49, characters: " ", window: pane.window))
        #expect(pane.offset > 100)
        pane.window.close()
    }

    /// A plain-text message in the Mac's pane, and the pane's scroll view: the tallest in the window.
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
    @Test func aClickInThePaneLetsTheKeysScrollIt() async throws {
        let (window, scroll) = try await plainPane()
        let inBody = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        // Before a click the keys are not the pane's; a field elsewhere (the search field) has the focus.
        let search = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(search)
        window.makeFirstResponder(search)
        NSApp.sendEvent(try key(121, window: window))
        #expect(scroll.contentView.bounds.origin.y == 0)
        NSApp.sendEvent(try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: inBody, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        NSApp.sendEvent(try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: inBody, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
        try await runLoopTurned()
        NSApp.sendEvent(try key(121, window: window))
        let paged = scroll.contentView.bounds.origin.y
        #expect(paged > 100)
        // The focus moved on (Tab to the list, say) and back: the keys are not the pane's again
        // until it is clicked.
        let list = Focusable()
        window.contentView?.addSubview(list)
        let before = window.firstResponder
        window.makeFirstResponder(list)
        NSApp.sendEvent(try key(121, window: window))
        #expect(scroll.contentView.bounds.origin.y == paged)
        window.makeFirstResponder(before)
        NSApp.sendEvent(try key(121, window: window))
        #expect(scroll.contentView.bounds.origin.y == paged)
        window.close()
    }

    /// A field in the pane (an invitation's comment) keeps the focus a click gives it.
    @Test func aFieldInThePaneKeepsTheFocusAClickGivesIt() async throws {
        let (window, scroll) = try await plainPane()
        let comment = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        scroll.documentView?.addSubview(comment)
        let inField = comment.convert(NSPoint(x: 10, y: 10), to: nil)
        NSApp.sendEvent(try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: inField, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        NSApp.sendEvent(try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: inField, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
        window.makeFirstResponder(comment)
        try await runLoopTurned()
        #expect((window.firstResponder as? NSTextView)?.delegate === comment)
        window.close()
    }

    /// A click inside the field that has the focus (to move the caret or select a word) keeps it.
    @Test func aClickInsideTheFocusedFieldKeepsIt() async throws {
        let (window, scroll) = try await plainPane()
        let comment = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        scroll.documentView?.addSubview(comment)
        window.makeFirstResponder(comment)
        let inField = comment.convert(NSPoint(x: 10, y: 10), to: nil)
        NSApp.sendEvent(try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: inField, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        NSApp.sendEvent(try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: inField, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
        try await runLoopTurned()
        #expect((window.firstResponder as? NSTextView)?.delegate === comment)
        window.close()
    }

    /// A click on what lies over the part of the focused field scrolled out of sight (the held
    /// header) is a click elsewhere: the field gives up the focus.
    @Test func aClickOverAFieldsHiddenPartIsElsewhere() async throws {
        let (window, scroll) = try await plainPane()
        let comment = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        scroll.documentView?.addSubview(comment)
        window.makeFirstResponder(comment)
        // Scrolled so the field's top half is above the pane's scroll view, under the header.
        let fieldTop = comment.convert(NSPoint(x: 0, y: comment.isFlipped ? 0 : 60), to: scroll.documentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: fieldTop.y + 30))
        scroll.reflectScrolledClipView(scroll.contentView)
        let hidden = comment.convert(NSPoint(x: 10, y: comment.isFlipped ? 5 : 55), to: nil)
        let visible = scroll.convert(scroll.bounds, to: nil)
        try #require(!visible.contains(hidden), "the point is over the field's hidden part")
        try #require((window.firstResponder as? NSTextView)?.delegate === comment, "the field has the focus")
        NSApp.sendEvent(try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: hidden, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        NSApp.sendEvent(try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: hidden, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)))
        try await runLoopTurned()
        #expect((window.firstResponder as? NSTextView)?.delegate !== comment)
        window.close()
    }

    /// What had the keys after a click going away (the message's page made anew by Download
    /// pictures) leaves them the pane's: the owner did not move the focus.
    @Test func thePaneKeepsTheKeysWhenWhatHadThemGoes() async throws {
        let (window, scroll) = try await plainPane()
        // The page as the app holds it: only by the view tree, so it is freed once taken out.
        weak var gone: Focusable?
        try autoreleasepool {
            let page = Focusable(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
            gone = page
            scroll.documentView?.addSubview(page)
            let inPage = page.convert(NSPoint(x: 10, y: 10), to: nil)
            NSApp.sendEvent(try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: inPage, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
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
        window.close()
    }

    /// Which keys scroll the pane: none with Command, Option or Control held, and no arrow with
    /// Shift, which selects.
    @Test func whichKeysAFieldUses() {
        #expect(PaneScrollKey.space(shifted: false).fieldsUseIt)
        #expect(PaneScrollKey.lineDown.fieldsUseIt)
        #expect(!PaneScrollKey.pageDown.fieldsUseIt)
        #expect(!PaneScrollKey.bottom.fieldsUseIt)
        #expect(PageFocus.field.takes(.lineUp))
        #expect(!PageFocus.field.takes(.pageUp))
        #expect(PageFocus.button.takes(.space(shifted: false)))
        #expect(!PageFocus.button.takes(.lineDown))
        #expect(!PageFocus.none.takes(.space(shifted: false)))
    }

    @Test func whichKeysScroll() {
        #expect(PaneScrollKey(keyCode: 121, modifiers: []) == .pageDown)
        #expect(PaneScrollKey(keyCode: 116, modifiers: []) == .pageUp)
        #expect(PaneScrollKey(keyCode: 49, modifiers: []) == .space(shifted: false))
        #expect(PaneScrollKey(keyCode: 49, modifiers: .shift) == .space(shifted: true))
        #expect(PaneScrollKey(keyCode: 125, modifiers: .function) == .lineDown)
        #expect(PaneScrollKey(keyCode: 126, modifiers: []) == .lineUp)
        #expect(PaneScrollKey(keyCode: 119, modifiers: []) == .bottom)
        #expect(PaneScrollKey(keyCode: 115, modifiers: []) == .top)
        #expect(PaneScrollKey(keyCode: 125, modifiers: .shift) == nil)
        #expect(PaneScrollKey(keyCode: 121, modifiers: .command) == nil)
        #expect(PaneScrollKey(keyCode: 49, modifiers: .control) == nil)
        #expect(PaneScrollKey(keyCode: 126, modifiers: .option) == nil)
        #expect(PaneScrollKey(keyCode: 0, modifiers: []) == nil)
    }

    /// A key never scrolls past the pane's ends, its insets counted, and a pane shorter than its
    /// window stays at its top.
    @Test func aKeyStaysInsideThePane() {
        #expect(PaneScrollKey.space(shifted: false).offset(from: 0, visible: 500, total: 2_000) == 460)
        #expect(PaneScrollKey.space(shifted: true).offset(from: 460, visible: 500, total: 2_000) == 0)
        #expect(PaneScrollKey.pageDown.offset(from: 0, visible: 500, total: 2_000) == 460)
        #expect(PaneScrollKey.pageDown.offset(from: 1_400, visible: 500, total: 2_000) == 1_500)
        #expect(PaneScrollKey.lineUp.offset(from: 10, visible: 500, total: 2_000) == 0)
        #expect(PaneScrollKey.bottom.offset(from: 0, visible: 500, total: 300) == 0)
        #expect(PaneScrollKey.top.offset(from: 900, visible: 500, total: 2_000, insets: (28, 0)) == -28)
        #expect(PaneScrollKey.bottom.offset(from: 0, visible: 500, total: 2_000, insets: (28, 20)) == 1_520)
    }

    /// Presses `event` in the message's body, through its window as a key the owner types, and returns
    /// once the page has handled it.
    /// Waits for `page.settle()`, and throws `WaitRanOut` when the page has not handled its keys
    /// within `waitLimit`: a page that never answers fails the test there.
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
