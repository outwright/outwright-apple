// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import OutwrightClientFakes
import Synchronization
import Testing
import WebKit

@testable import OutwrightUI

/// The compose editor in a real web view: one editor in one window takes the owner's formatting,
/// the signature swaps, pastes and drops, and what it reports and when, page after page of the
/// body; a few more editors for what needs a page not yet written in, and for the lock that keeps
/// a message's content from running.
@MainActor @Suite(.serialized) struct ComposeEditorScenarioTests {
    private static let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="

    /// A paste event as the pasteboard would send it, at the body's end: HTML, text, or a PNG file.
    private static let paste = """
        const range = document.createRange();
        range.selectNodeContents(document.body);
        range.collapse(false);
        getSelection().removeAllRanges();
        getSelection().addRange(range);
        const data = new DataTransfer();
        if (html) data.setData("text/html", html);
        if (typeof text === "string") data.setData("text/plain", text);
        if (typeof png === "string") {
          const bytes = Uint8Array.from(atob(png), (c) => c.charCodeAt(0));
          data.items.add(new File([bytes], "a.png", { type: "image/png" }));
        }
        document.body.dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }));
        """

    private static let caretAtEnd = """
        const range = document.createRange();
        range.selectNodeContents(document.body.lastChild);
        range.collapse(false);
        getSelection().removeAllRanges();
        getSelection().addRange(range);
        """

    /// An editor holding `html`, loaded in a window.
    private func editor(
        _ html: String, events: EditorEventsRecord, allowRemote: Bool = false, spare: Bool = false,
        onUnavailable: @escaping @MainActor () -> Void = {}
    ) async throws -> EditorPane {
        let spares = SpareWebViews()
        if spare {
            spares.prepare(.editor)
            try await waitUntil("a spare editor ready") { spares.hasReady(.editor) }
        }
        let controller = EditorController(
            html: html, allowRemote: allowRemote, pictures: [:], events: events, onUnavailable: onUnavailable)
        let webView = controller.makeWebView(spares: spares)
        #expect(spares.hasReady(.editor) == false, "a spare ready is the one taken")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(webView)
        try await waitUntil("the editor's page loaded") { controller.loads > 0 }
        try #require(controller.loads == 1)
        let pane = EditorPane(controller: controller, webView: webView, window: window)
        try await pane.trackTimers()
        return pane
    }

    @Test(.scenario) func theEditorTakesFormattingSignaturesAndPastes() async throws {
        let events = EditorEventsRecord()
        let pane = try await editor(
            #"<div><br></div><div id="Signature">Anna</div>"#, events: events, allowRemote: true, spare: true)
        defer { pane.close() }
        let controller = pane.controller

        @MainActor func bodyHTML() async throws -> String { try #require(await controller.currentContent()).html }
        /// The body `html`, nothing selected, and what the events recorded forgotten.
        @MainActor func reset(_ html: String) async throws {
            try await pane.world("document.body.innerHTML = html; getSelection().removeAllRanges();", ["html": html])
            events.forget()
        }
        /// Selects the text of the element `selector` names, from `start` to `end` of its first text.
        @MainActor func select(_ selector: String, from start: Int = 0, to end: Int? = nil) async throws {
            try await pane.world("""
                const text = document.querySelector(selector).firstChild;
                const range = document.createRange();
                range.setStart(text, start);
                range.setEnd(text, end < 0 ? text.length : end);
                getSelection().removeAllRanges();
                getSelection().addRange(range);
                """, ["selector": selector, "start": start, "end": end ?? -1])
        }

        try await step("focused before it was ever written in, the caret is at the top, above the signature") {
            controller.focus()
            await controller.settle()
            try await pane.world(#"document.execCommand("insertText", false, "Hej");"#)
            let html = try await bodyHTML()
            let typed = try #require(html.range(of: "Hej"))
            let signature = try #require(html.range(of: "Signature"))
            #expect(typed.lowerBound < signature.lowerBound)
        }
        try await step("formatting the selection is reported, bold in the text and the bar") {
            try await reset("<p>Hej Bo</p>")
            try await pane.world("""
                const text = document.querySelector("p").firstChild;
                const range = document.createRange();
                range.setStart(text, 4);
                range.setEnd(text, 6);
                getSelection().removeAllRanges();
                getSelection().addRange(range);
                """)
            controller.apply(.bold)
            try await waitUntil("bold reported") {
                events.changes.last.map { $0.html.contains("<b>Bo</b>") || $0.html.contains("<strong>Bo</strong>") } == true
            }
            #expect(events.selections.last?.bold == true)
        }
        try await step("font, size and colour are written as inline styles and read back, the defaults remove them") {
            try await reset("<div>Hej <span>Bo</span></div>")
            try await select("span")
            controller.apply(.font(.georgia))
            controller.apply(.size(.large))
            controller.apply(.colour(.red))
            try await waitUntil("colour reported") { events.selections.last?.colour == .red }
            var html = try await bodyHTML()
            #expect(html.contains("font-family: Georgia") && html.contains("font-size: x-large"))
            #expect(html.contains("color: rgb(192, 0, 0)") || html.lowercased().contains("color: #c00000"))
            #expect(!html.contains("<font"))
            let selection = try #require(events.selections.last)
            #expect(selection.font == .georgia && selection.size == .large)
            controller.apply(.font(nil))
            controller.apply(.size(.normal))
            controller.apply(.colour(nil))
            try await waitUntil("defaults reported") {
                events.selections.last.map { $0.colour == nil && $0.font == nil && $0.size == .normal } == true
            }
            html = try await bodyHTML()
            #expect(!html.contains("Georgia") && !html.contains("x-large") && !html.contains("192") && html.contains("Bo"))
            controller.apply(.size(.large))
            try await waitUntil("large") { events.selections.last?.size == .large }
            controller.apply(.size(.normal))
            try await waitUntil("normal") { events.selections.last?.size == .normal }
            #expect(!(try await bodyHTML()).contains("font-size"), "Normal after Large leaves no size")
        }
        try await step("a paragraph style and alignment change the paragraph, over mixed paragraphs too") {
            try await reset("<div>Hej Bo</div>")
            try await select("div", from: 1, to: 2)
            controller.apply(.style(.heading2))
            try await waitUntil("heading") { events.selections.last?.style == .heading2 }
            #expect(try await bodyHTML().contains("<h2>Hej Bo</h2>"))
            controller.apply(.align(.centre))
            try await waitUntil("centre") { events.selections.last?.alignment == .centre }
            #expect(try await bodyHTML().contains("text-align: center"))
            controller.apply(.style(.normal))
            try await waitUntil("normal") { events.selections.last?.style == .normal }
            let normal = try await bodyHTML()
            #expect(!normal.contains("<h2") && normal.contains("<div"))
            try await reset("<div>Hej</div><h1>Bo</h1>")
            try await pane.world("""
                const range = document.createRange();
                range.setStart(document.querySelector("div").firstChild, 1);
                range.setEnd(document.querySelector("h1").firstChild, 1);
                getSelection().removeAllRanges();
                getSelection().addRange(range);
                """)
            try await waitUntil("mixed") { events.selections.last.map { $0.hasRange && $0.style == nil } == true }
            controller.apply(.style(.heading1))
            await controller.settle()
            let mixed = try await bodyHTML()
            #expect(mixed.contains("<h1>Hej</h1>") && mixed.contains("<h1>Bo</h1>"))
            try await reset("<div>Hej</div><div>Bo</div>")
            try await pane.world("""
                const blocks = document.querySelectorAll("div");
                const range = document.createRange();
                range.setStart(blocks[0].firstChild, 1);
                range.setEnd(blocks[1].firstChild, 1);
                getSelection().removeAllRanges();
                getSelection().addRange(range);
                """)
            try await waitUntil("plain paragraphs") { events.selections.last?.hasRange == true }
            #expect(events.selections.last?.style == .normal)
        }
        try await step("strikethrough and clear formatting, then indent and outdent, in text and in a list") {
            try await reset(#"<h2 style="text-align: center;">Hej <span>Bo</span></h2>"#)
            try await select("span")
            controller.apply(.strikethrough)
            try await waitUntil("struck") { events.selections.last?.strikethrough == true }
            controller.apply(.bold)
            controller.apply(.colour(.blue))
            try await waitUntil("blue") { events.selections.last?.colour == .blue }
            controller.apply(.clearFormatting)
            try await waitUntil("cleared") { events.selections.last.map { !$0.strikethrough && $0.colour == nil } == true }
            let cleared = try await bodyHTML()
            for gone in ["<b>", "<strong", "<strike", "<s>", "line-through", "color", "font-weight", "text-align"] {
                #expect(!cleared.contains(gone), "\(gone) in \(cleared)")
            }
            #expect(cleared.contains("<h2"), "the heading stays")
            try await reset(#"<div>Hej</div><div id="two">Bo</div>"#)
            try await select("#two", from: 1, to: 1)
            controller.apply(.indent)
            try await waitUntil("indented") { events.selections.last?.indented == true }
            let indented = try await bodyHTML()
            #expect(indented.contains("<blockquote") && !indented.contains("type=\"cite\""))
            controller.apply(.outdent)
            try await waitUntil("outdented") { events.selections.last?.indented == false }
            #expect(!(try await bodyHTML()).contains("<blockquote"))
            try await reset(#"<ul><li>Hej</li><li id="two">Bo</li></ul>"#)
            try await select("#two", from: 1, to: 1)
            controller.apply(.indent)
            try await waitUntil("list indented") { events.selections.last?.indented == true }
            #expect(try await bodyHTML().components(separatedBy: "<ul").count == 3)
        }
        try await step("each format is one undo step") {
            try await reset("<div>Hej <span>Bo</span></div>")
            try await select("span")
            // One at a time, as taps are: AppKit makes one undo step of all done in one turn of the run loop.
            controller.apply(.colour(.blue))
            try await waitUntil("blue") { events.selections.last?.colour == .blue }
            controller.apply(.size(.huge))
            try await waitUntil("huge") { events.selections.last?.size == .huge }
            controller.apply(.align(.right))
            try await waitUntil("right") { events.selections.last?.alignment == .right }
            try await pane.world(#"document.execCommand("undo")"#)
            var html = try await bodyHTML()
            #expect(!html.contains("text-align: right") && html.contains("xx-large"))
            try await pane.world(#"document.execCommand("undo")"#)
            html = try await bodyHTML()
            #expect(!html.contains("xx-large") && html.contains("color"))
            try await pane.world(#"document.execCommand("undo")"#)
            #expect(!(try await bodyHTML()).contains("color"))
        }
        try await step("the signature is swapped whole, wherever the owner typed in it, and undo brings the old one back") {
            try await reset(#"<p>Hej</p><div id="Signature">Bo</div>"#)
            try await pane.world("""
                const text = document.getElementById("Signature").firstChild;
                const range = document.createRange();
                range.setStart(text, 1);
                range.collapse(true);
                getSelection().removeAllRanges();
                getSelection().addRange(range);
                document.execCommand("insertText", false, "typed");
                """)
            controller.replaceSignature(html: "<p>Eva</p>", addingWhenMissing: false)
            await controller.settle()
            var html = try await bodyHTML()
            #expect(html.contains(#"<div id="Signature"><p>Eva</p></div>"#) && !html.contains("typed"))
            try await reset(#"<p>Hej</p><div id="Signature">Bo</div>"#)
            try await pane.world("""
                const range = document.createRange();
                range.setStart(document.querySelector("p").firstChild, 3);
                range.collapse(true);
                getSelection().removeAllRanges();
                getSelection().addRange(range);
                document.execCommand("insertText", false, " Eva");
                """)
            controller.replaceSignature(html: "<p>Eva</p>", addingWhenMissing: false)
            await controller.settle()
            try await pane.world(#"document.execCommand("undo")"#)
            html = try await pane.until(#"<div id="Signature">Bo</div>"#)
            #expect(html.contains("Hej Eva"), "undo (⌘Z) brings the old signature back, and what was typed stays")
            try await reset("<p>Hej</p>")
            let before = try await bodyHTML()
            controller.replaceSignature(html: "<p>Eva</p>", addingWhenMissing: false)
            await controller.settle()
            #expect(try await bodyHTML() == before, "no signature, none added where the message started without")
        }
        try await step("a signature is added at the end where the message had none, swapped outside a quote, and keeps its place when empty") {
            try await reset("<p>Hej</p>")
            controller.replaceSignature(html: "<p>Eva</p>", addingWhenMissing: true)
            await controller.settle()
            #expect(try await bodyHTML().hasSuffix(#"<div id="Signature"><p>Eva</p></div>"#))
            try await reset(#"<p>Hej</p><blockquote><div id="Signature">Bo</div></blockquote><div id="Signature">Anna</div>"#)
            controller.replaceSignature(html: "<p>Eva</p>", addingWhenMissing: false)
            await controller.settle()
            #expect(try await bodyHTML().contains(
                #"<blockquote><div id="Signature">Bo</div></blockquote><div id="Signature"><p>Eva</p></div>"#))
            try await reset(#"<p>Hej</p><div id="Signature">Bo</div>"#)
            controller.replaceSignature(html: "", addingWhenMissing: false)
            await controller.settle()
            #expect(!(try await bodyHTML()).contains("Bo"))
            controller.replaceSignature(html: "<p>Eva</p><p>Ek</p>", addingWhenMissing: false)
            await controller.settle()
            let html = try await bodyHTML()
            #expect(html.contains(#"<div id="Signature"><p>Eva</p><p>Ek</p></div>"#) && html.contains("Hej"))
        }
        try await step("an indented signature, of one line or several, is still swapped whole") {
            try await reset(#"<div>Hej</div><div id="Signature"><div id="name">Bo</div></div>"#)
            try await select("#name", from: 1, to: 1)
            controller.apply(.indent)
            try await waitUntil("indented") { events.selections.last?.indented == true }
            controller.replaceSignature(html: "<div>Eva</div>", addingWhenMissing: true)
            await controller.settle()
            var html = try await bodyHTML()
            #expect(html.components(separatedBy: #"id="Signature""#).count == 2 && html.contains("Eva") && !html.contains(">Bo<"))
            for line in ["#anna", "#phone"] {
                try await reset(
                    #"<div>Hej</div><div id="Signature"><div id="anna">Anna</div><div id="phone">Phone</div></div>"#)
                try await select(line, from: 1, to: 1)
                controller.apply(.indent)
                try await waitUntil("indented") { events.selections.last?.indented == true }
                controller.replaceSignature(html: "<div>Eva</div>", addingWhenMissing: false)
                await controller.settle()
                html = try await bodyHTML()
                #expect(html.components(separatedBy: #"id="Signature""#).count == 2, "\(line): \(html)")
                #expect(html.contains("Eva") && !html.contains("Anna") && !html.contains("Phone") && html.contains("Hej"))
            }
        }
        try await step("a picture goes in at the caret, also once the selection has left the body, and a link goes in with its text") {
            try await reset("<p>AB</p>")
            try await pane.selecting("""
                const range = document.createRange();
                range.setStart(document.querySelector("p").firstChild, 1);
                range.collapse(true);
                getSelection().removeAllRanges();
                getSelection().addRange(range);
                """)
            try await pane.selecting("getSelection().removeAllRanges();")
            controller.insertPicture(contentID: "a@example.org")
            await controller.settle()
            #expect(try await bodyHTML().contains(#"A<img src="cid:a@example.org">B"#))
            try await reset("<p>Se </p>")
            try await pane.world("""
                const range = document.createRange();
                range.selectNodeContents(document.querySelector("p"));
                getSelection().removeAllRanges();
                getSelection().addRange(range);
                """)
            try await waitUntil("a range") { events.selections.last?.hasRange == true }
            try await pane.world("getSelection().collapseToEnd();")
            try await waitUntil("no range") { events.selections.last?.hasRange == false }
            controller.apply(.link(URL(string: "https://example.org/a"), text: "sidan"))
            await controller.settle()
            #expect(try await bodyHTML().contains(#"<a href="https://example.org/a">sidan</a>"#))
        }
        try await step("a paste is cleaned, loses the appearance of its app and its ids, and text stays text") {
            try await reset("<p>Hej</p>")
            let hostile = #"<p>Kept text</p><script>alert(1)</script><img src="cid:x@example.org" onerror="alert(1)">"#
                + #"<iframe src="https://example.org/"></iframe><a href=" java&#9;script:alert(1)">a link</a>"#
                + #"<form action="https://example.org/"><input></form>"#
            try await pane.world(Self.paste, ["html": hostile])
            var html = try await bodyHTML()
            #expect(html.contains("Kept text") && html.contains("a link"))
            for gone in ["<script", "onerror", "<iframe", "javascript", "<form", "<input"] {
                #expect(!html.lowercased().contains(gone), "\(gone)")
            }
            try await reset("<div>Hej</div>")
            let appearance = #"<div style="color: rgb(255, 255, 255); background-color: rgb(28, 28, 30);">"#
                + #"<span style="color: #f2f2f7; font-weight: bold;">Mörk</span> <font color="white">Vit</font> "#
                + #"<span style="color: rgb(200, 0, 0);">Röd</span> <span style="background: #1c1c1e;">Bakgrund</span> "#
                + #"<span style="background-color: rgb(255, 230, 0);">Markerad</span></div>"#
                + #"<p style="color: rgb(0, 0, 0); background-color: rgb(255, 255, 255);">Ljus</p>"#
                + #"<p style="color: #333333;">Grå</p>"#
            try await pane.world(Self.paste, ["html": appearance])
            html = try await bodyHTML().lowercased()
            for gone in ["255, 255, 255", "#f2f2f7", "242, 242, 247", "\"white\"", "28, 28, 30", "#1c1c1e", "rgb(0, 0, 0)",
                "#333333", "51, 51, 51"] {
                #expect(!html.contains(gone), "\(gone)")
            }
            #expect(html.contains("bold") && html.contains("rgb(200, 0, 0)") && html.contains("rgb(255, 230, 0)"))
            for text in ["mörk", "vit", "röd", "bakgrund", "markerad", "ljus", "grå"] { #expect(html.contains(text), "\(text)") }
            try await reset("<div>Hej</div>")
            try await pane.world(Self.paste, ["html": #"<span style="color: \#(TextColour.grey.hex);">Bo</span>"#])
            #expect(try await pane.until("Bo").contains("color"), "the Grey swatch is the owner's choice and stays")
            try await reset("<div>Hej</div><div><br></div>")
            try await pane.world(Self.paste, ["html": #"<div id="Signature">Bo</div><div id="x">Eva</div><p id="y">Ek</p>"#])
            try await pane.world(Self.paste, ["html": "", "text": "<b>fet</b>"])
            html = try await bodyHTML()
            #expect(html.contains("Bo") && !html.contains("id=") && html.contains("&lt;b&gt;fet"))
        }
        try await step("a picture pasted or dropped goes in as the message's own, a file that is no picture is attached, one at a time") {
            try await reset("<p>Hej</p>")
            events.pastedIDs = ["p@example.org", "q@example.org"]
            try await pane.world(Self.paste, ["html": "", "png": Self.png])
            try await pane.until(#"<img src="cid:p@example.org">"#)
            #expect(events.pasted.map { $0.map(\.data) } == [[Data(base64Encoded: Self.png)]])
            try await pane.world(#"document.execCommand("undo")"#)
            var html = ""
            try await waitUntilAsync("the picture taken out") {
                html = await controller.currentContent()?.html ?? "<img"
                return !html.contains("<img")
            }
            #expect(html.contains("Hej"), "undo (⌘Z) takes the picture out and the text stays")
            try await reset("<p>Hej</p>")
            events.pastedIDs = ["r@example.org", "s@example.org"]
            try await pane.world("""
                const data = new DataTransfer();
                const bytes = Uint8Array.from(atob(png), (c) => c.charCodeAt(0));
                data.items.add(new File([bytes], "a.png", { type: "image/png" }));
                data.items.add(new File([bytes], "b.png", { type: "image/png" }));
                data.items.add(new File([new Uint8Array([37, 80, 68, 70])], "a.pdf", { type: "application/pdf" }));
                data.items.add(new File([new Uint8Array([2])], "b.bin", { type: "application/octet-stream" }));
                const box = document.querySelector("p").getBoundingClientRect();
                document.body.dispatchEvent(new DragEvent("drop", { dataTransfer: data, clientX: box.right - 1,
                  clientY: box.top + box.height / 2, bubbles: true, cancelable: true }));
                """, ["png": Self.png])
            try await waitUntil("both files dropped") { events.dropped.count == 2 }
            html = try await pane.until("cid:s@example.org")
            #expect(events.pasted.map(\.count) == [1, 1], "the pictures go one at a time")
            #expect(events.dropped.map { $0.map(\.name) } == [["a.pdf"], ["b.bin"]])
            #expect(html.contains("cid:r@example.org"))
            try await reset("<p>Hej</p>")
            events.pastedIDs = ["b@example.org"]
            try await pane.world("""
                const bytes = Uint8Array.from(atob(png), (c) => c.charCodeAt(0));
                const url = URL.createObjectURL(new Blob([bytes], { type: "image/png" }));
                document.body.insertAdjacentHTML("beforeend", '<img src="' + url + '">');
                """, ["png": Self.png])
            html = try await bodyHTML()
            #expect(html.contains(#"<img src="cid:b@example.org">"#) && !html.contains("blob:"))
        }
        try await step("a picture from the web pasted is fetched by the app and goes in as the message's own, one that can't be read takes no place") {
            try await reset("<p>Hej</p>")
            try await pane.world(Self.paste, ["html": #"<p>Se</p><img src="https://example.org/a.png">"#])
            let html = try await pane.until(#"<img src="cid:0@example.org">"#)
            #expect(events.fetched == [[try #require(URL(string: "https://example.org/a.png"))]])
            #expect(!html.contains("https://example.org/a.png"))
            try await reset("<p>Hej</p>")
            try await pane.world(Self.paste, ["html": #"<p>Se</p><img src="https://[x"><img src="https://example.org/b.png">"#])
            let second = try await pane.until(#"<img src="cid:1@example.org">"#)
            #expect(!second.contains("cid:0@example.org"))
        }
        try await step("whitespace is no content, a picture is") {
            try await reset("&nbsp; <br> <p> </p><div><br></div>")
            #expect(try #require(await controller.currentContent()).hasContent == false)
            try await reset(#"<p><img src="cid:x@example.org"></p>"#)
            #expect(try #require(await controller.currentContent()).hasContent == true)
        }
        try await step("typing is reported at most every 300 ms, and typing on at most every two seconds, by the page's own clock") {
            // Typing on the page's own clock leaves its report pending as the test's clock takes over.
            try await pane.world(Self.caretAtEnd + #"document.execCommand("insertText", false, " x");"#)
            try await pane.stopClock()
            try await reset("<p>Hej</p>")
            try await pane.world(Self.caretAtEnd)
            for edit in 0..<10 {
                try await pane.world(#"document.execCommand("insertText", false, " k" + n + ";");"#, ["n": edit])
                try await pane.advance(50)
            }
            // The report the page's own clock had pending is gone by now: it never comes in between.
            try await waitUntilAsync("the page's own timers done") {
                (try? await pane.world("return globalThis.outwrightRealPending?.size ?? 0")) as? Int == 0
            }
            await controller.settle()
            #expect(events.changes.isEmpty, "no pause yet")
            try await pane.advance(EditorScript.interval - 50)
            try await waitUntil("the report after the pause") { !events.changes.isEmpty }
            await controller.settle()
            #expect(events.changes.count == 1)
            #expect((0..<10).allSatisfy { events.changes.last?.html.contains(" k\($0);") == true })
            events.forget()
            for _ in 0..<30 {
                try await pane.world(#"document.execCommand("insertText", false, "k");"#)
                try await pane.advance(100)
            }
            try await waitUntil("reported while typing") { !events.changes.isEmpty }
            await controller.settle()
            #expect(events.changes.count == 1)
            try await pane.advance(EditorScript.interval)
            try await waitUntil("reported after the pause") { events.changes.count > 1 }
            await controller.settle()
            #expect(events.changes.count == 2 && events.changes.last?.html.contains(String(repeating: "k", count: 30)) == true)
            try await pane.resumeClock()
        }
        try await step("the editor comes back after its process ends, with what was typed") {
            try await reset("<p>Hej</p>")
            try await pane.world("""
                const range = document.createRange();
                range.selectNodeContents(document.querySelector("p"));
                range.collapse(false);
                getSelection().removeAllRanges();
                getSelection().addRange(range);
                document.execCommand("insertText", false, " Bo");
                """)
            try await waitUntil("reported") { events.changes.last?.html.contains("Hej Bo") == true }
            let loads = controller.loads
            controller.webViewWebContentProcessDidTerminate(pane.webView)
            try await waitUntil("loaded again") { controller.loads == loads + 1 }
            let shown = try await pane.webView.evaluateJavaScript("document.body.innerHTML") as? String
            #expect(shown?.contains("Hej Bo") == true)
        }
    }

    @Test(.scenario) func aPageNotYetWrittenIn() async throws {
        try await step("the first keystroke is told at once and a body read says whether it was edited, the typing included") {
            let events = EditorEventsRecord()
            let pane = try await editor("<p>Hej</p>", events: events)
            defer { pane.close() }
            try await pane.stopClock()
            #expect(try #require(await pane.controller.currentContent()).edited == false)
            try await pane.world(Self.caretAtEnd + #"document.execCommand("insertText", false, " Bo");"#)
            let read = try #require(await pane.controller.currentContent())
            #expect(events.changes.isEmpty, "read before the change was reported")
            #expect(read.edited && read.html.contains("Hej Bo"))
            await pane.controller.settle()
            #expect(events.edits == 1, "told at once, before the body was reported")
        }
        try await step("an editor going hands over what was typed since the last report") {
            let events = EditorEventsRecord()
            let pane = try await editor("<p>Hej</p>", events: events)
            defer { pane.close() }
            try await pane.world("""
                const range = document.createRange();
                range.selectNodeContents(document.querySelector("p"));
                range.collapse(false);
                getSelection().removeAllRanges();
                getSelection().addRange(range);
                document.execCommand("insertText", false, " Bo");
                """)
            pane.controller.dismantle()
            let last = try #require(events.going)
            let read = try #require(await last.value)
            #expect(read.edited && read.html.contains("Hej Bo"))
        }
        try await step("a touch before the page has loaded focuses the body once it has, and a read before answers at once with nothing typed") {
            let events = EditorEventsRecord()
            let controller = EditorController(html: "<p>Hej</p>", allowRemote: false, pictures: [:], events: events)
            let webView = controller.makeWebView()
            #expect(await controller.currentContent() == nil)
            #expect(controller.loads == 0, "answered without waiting for the page")
            controller.touched()
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
            window.contentView?.addSubview(webView)
            let pane = EditorPane(controller: controller, webView: webView, window: window)
            defer { pane.close() }
            try await waitUntil("the page loaded") { controller.loads == 1 }
            try await waitUntilAsync("the body focused") {
                (try? await pane.world("""
                    const at = getSelection();
                    return at.rangeCount > 0 && document.body.contains(at.anchorNode);
                    """)) as? Bool == true
            }
        }
        try await step("where pictures from the web are not allowed a pasted one is never fetched, the rest of the paste goes in") {
            let events = EditorEventsRecord()
            let pane = try await editor("<p>Hej</p>", events: events, allowRemote: false)
            defer { pane.close() }
            try await pane.world(Self.paste, ["html": #"<p>Se</p><img src="https://example.org/a.png">"#])
            try await waitUntil("pasted") { events.changes.last?.html.contains("Se") == true }
            await pane.controller.settle()
            #expect(events.fetched.isEmpty)
            let html = try #require(await pane.controller.currentContent()).html
            #expect(html.contains("Se") && !html.contains("<img"))
        }
        try await step("a process that keeps ending is given up on, one that ends now and then is met each time") {
            var unavailable = 0
            let pane = try await editor("<p>Hej</p>", events: EditorEventsRecord(), onUnavailable: { unavailable += 1 })
            defer { pane.close() }
            let clock = EditorTestClock()
            pane.controller.now = { clock.now }
            for _ in 0..<6 {
                pane.controller.webViewWebContentProcessDidTerminate(pane.webView)
                clock.now += 31
            }
            #expect(unavailable == 0)
            for _ in 0..<4 {
                pane.controller.webViewWebContentProcessDidTerminate(pane.webView)
                clock.now += 1
            }
            #expect(unavailable == 1)
        }
    }

    @Test(.scenario) func theLockThatKeepsContentFromRunning() async throws {
        let seen = Mutex<[String]>([])
        let server = FakeHTTPServer { request in
            seen.withLock { $0.append(request.path) }
            return FakeHTTPResponse(status: 404)
        }
        let port = try await server.start()
        defer { server.stop() }
        let base = "http://127.0.0.1:\(port)"
        let probe = EditorConfiguration.userScript("globalThis.outwrightProbe = () => 'ours';")

        /// The editor's web view holding `content`, loaded through the editor's own path.
        @MainActor func loaded(_ content: String, allowRemote: Bool = false) async throws -> WKWebView {
            let configuration = EditorConfiguration.make(
                allowRemote: allowRemote, cidHandler: CIDSchemeHandler(pictures: [:]), script: probe)
            let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
            let loads = LoadWatch()
            webView.navigationDelegate = loads
            EditorConfiguration.load(
                webView, page: EditorPage.html(content: content, allowRemote: allowRemote), allowRemote: allowRemote) {}
            try await waitUntil("the page loaded") { loads.finished }
            return webView
        }

        try await step("the content's script and event handlers never run, ours does in a world of its own the page cannot reach") {
            let content = #"<p>Hej</p><script>document.title='ran'</script><img src=x onerror="document.title='ran'">"#
                + #"<body onload="document.title='ran'">"#
            let webView = try await loaded(content)
            try await waitUntilAsync("the picture failed") {
                (try? await webView.evaluateJavaScript("document.images[0].complete")) as? Bool == true
            }
            #expect(try await webView.evaluateJavaScript("document.title") as? String != "ran")
            let answer = try await webView.callAsyncJavaScript(
                "return outwrightProbe()", arguments: [:], in: nil, contentWorld: EditorConfiguration.world) as? String
            #expect(answer == "ours")
            #expect(try await webView.evaluateJavaScript("typeof globalThis.outwrightProbe") as? String == "undefined")
        }
        try await step("nothing is fetched with pictures not allowed, and only pictures with them allowed") {
            let content = #"<p>Hej</p><img src="\#(base)/picture.png"><iframe src="\#(base)/frame"></iframe>"#
                + #"<link rel="stylesheet" href="\#(base)/style.css"><div style="background:url(\#(base)/background.png)">x</div>"#
                + #"<form action="\#(base)/form" method="post"><input name="a" value="b"></form>"#
                + #"<meta http-equiv="refresh" content="0; url=\#(base)/refresh">"#
            for allowRemote in [false, true] {
                seen.withLock { $0 = [] }
                // The page finishes loading once every load it started has ended: each was asked of the server by then.
                _ = try await loaded(content, allowRemote: allowRemote)
                #expect(seen.withLock { $0 }.sorted() == (allowRemote ? ["/background.png", "/picture.png"] : []))
            }
        }
        try await step("the body is written in: text put in by our script's world changes the body's text") {
            let webView = try await loaded("<p>Hej</p>")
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
}

@MainActor private struct EditorPane {
    let controller: EditorController
    let webView: EditorWebView
    let window: NSWindow

    /// Runs `body` in the editor's world.
    @discardableResult
    func world(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: EditorConfiguration.world)
    }

    /// Runs `body`, which changes the selection, and returns once the page has handled the change.
    func selecting(_ body: String) async throws {
        try await world("""
            globalThis.outwrightTestSelections = 0;
            document.addEventListener("selectionchange", () => { globalThis.outwrightTestSelections += 1; }, { once: true });
            """ + body)
        try await waitUntilAsync("the selection change handled") {
            (try? await world("return globalThis.outwrightTestSelections")) as? Int ?? 0 > 0
        }
    }

    /// The body once it holds `text`, read from the page until it does.
    @discardableResult
    func until(_ text: String) async throws -> String {
        var html = ""
        try await waitUntilAsync("the body holding \(text)") {
            html = await controller.currentContent()?.html ?? ""
            return html.contains(text)
        }
        return html
    }

    /// Notes the timers the editor's world sets on its own clock while they are pending, so
    /// `stopClock` can wait for them.
    func trackTimers() async throws {
        try await world("""
            const realSet = globalThis.setTimeout;
            const realClear = globalThis.clearTimeout;
            const pending = new Set();
            globalThis.setTimeout = (run, delay) => {
              const id = realSet(() => { pending.delete(id); run(); }, delay);
              pending.add(id);
              return id;
            };
            globalThis.clearTimeout = (id) => { pending.delete(id); realClear(id); };
            globalThis.outwrightRealPending = pending;
            """)
    }

    /// Puts the editor's world on a clock the test moves (`advance`): the script's timers wait for it,
    /// never for real time. A timer set on its own clock before (a report of earlier typing) is waited
    /// for and its message taken first, so it never fires while the test's clock runs.
    func stopClock() async throws {
        try await waitUntilAsync("the editor's own timers done") {
            (try? await world("return globalThis.outwrightRealPending?.size ?? 0")) as? Int == 0
        }
        await controller.settle()
        try await world("""
            globalThis.outwrightRealClock = { now: Date.now, setTimeout: globalThis.setTimeout, clearTimeout: globalThis.clearTimeout };
            let now = 0;
            let next = 1;
            const timers = new Map();
            Date.now = () => now;
            globalThis.setTimeout = (run, delay) => {
              const id = next++;
              timers.set(id, { at: now + Math.max(0, Number(delay) || 0), run });
              return id;
            };
            globalThis.clearTimeout = (id) => { timers.delete(id); };
            globalThis.outwrightTestAdvance = async (by) => {
              const end = now + by;
              for (;;) {
                let due = null;
                for (const [id, timer] of timers) {
                  if (timer.at <= end && (due === null || timer.at < timers.get(due).at)) due = id;
                }
                if (due === null) break;
                const timer = timers.get(due);
                timers.delete(due);
                now = timer.at;
                await timer.run();
              }
              now = end;
            };
            """)
    }

    /// Gives the editor's world its own clock back.
    func resumeClock() async throws {
        try await world("""
            Date.now = globalThis.outwrightRealClock.now;
            globalThis.setTimeout = globalThis.outwrightRealClock.setTimeout;
            globalThis.clearTimeout = globalThis.outwrightRealClock.clearTimeout;
            """)
    }

    /// Moves the editor's clock on by `milliseconds`, running each timer that comes due, in order.
    func advance(_ milliseconds: Int) async throws {
        try await world("await outwrightTestAdvance(by)", ["by": milliseconds])
    }

    func close() {
        controller.dismantle()
        window.close()
    }
}

@MainActor private final class EditorEventsRecord: ComposeEditorEvents {
    var changes: [EditorChange] = []
    var edits = 0
    var selections: [EditorSelection] = []
    var pasted: [[EditorMessage.PastedPicture]] = []
    var pastedIDs: [String] = []
    var dropped: [[EditorMessage.DroppedFile]] = []
    var fetched: [[URL]] = []
    var going: Task<EditorChange?, Never>?

    /// What the editor said so far is forgotten, between one step and the next.
    func forget() {
        changes = []
        edits = 0
        selections = []
        pasted = []
        pastedIDs = []
        dropped = []
        fetched = []
    }

    func editorChanged(_ change: EditorChange) { changes.append(change) }
    func editorGoing(_ lastRead: Task<EditorChange?, Never>) { going = lastRead }
    func editorEdited() { edits += 1 }
    func editorSelected(_ selection: EditorSelection) { selections.append(selection) }
    func editorPasted(_ pictures: [EditorMessage.PastedPicture], failed: ComposeModel.AttachFailures) async -> [String?] {
        pasted.append(pictures)
        let ids = Array(pastedIDs.prefix(pictures.count))
        pastedIDs.removeFirst(ids.count)
        return ids
    }
    func editorDropped(_ files: [EditorMessage.DroppedFile], failed: ComposeModel.AttachFailures) async {
        dropped.append(files)
    }
    /// Each address its own id, by its place among those asked; none for one that couldn't be read.
    func editorFetched(_ urls: [URL?]) async -> [String?] {
        fetched.append(urls.compactMap { $0 })
        return urls.enumerated().map { index, url in url.map { _ in "\(index)@example.org" } }
    }
}

/// A clock a test moves.
@MainActor private final class EditorTestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor private final class LoadWatch: NSObject, WKNavigationDelegate {
    var finished = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) { finished = true }
}
#endif
