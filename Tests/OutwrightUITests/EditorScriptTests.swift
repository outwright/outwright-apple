// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import OutwrightClientFakes
import Testing
import WebKit

@testable import OutwrightUI

/// The editing script and its bridge, in a real editor in a window, its events to a recording fake.
@MainActor @Suite(.serialized) struct EditorScriptTests {
    /// An editor holding `html`, loaded in a window.
    private func editor(
        _ html: String, events: RecordingEvents, allowRemote: Bool = false, spare: Bool = false,
        onUnavailable: @escaping @MainActor () -> Void = {}
    ) async throws -> Editor {
        let spares = SpareWebViews()
        if spare {
            spares.prepare(.editor)
            try await waitUntil("a spare editor ready") { spares.hasReady(.editor) }
        }
        let controller = EditorController(
            html: html, allowRemote: allowRemote, pictures: [:], events: events, onUnavailable: onUnavailable)
        let webView = controller.makeWebView(spares: spares)
        #expect(spares.hasReady(.editor) == false, "a spare ready is the one taken")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(webView)
        try await waitUntil("the editor's page loaded") { controller.loads > 0 }
        try #require(controller.loads == 1)
        return Editor(controller: controller, webView: webView, window: window)
    }

    /// In a view made new or one made ahead (`SpareWebViews`) alike.
    @Test(arguments: [false, true]) func formattingTheSelectionIsReported(spare: Bool) async throws {
        let events = RecordingEvents()
        let editor = try await editor("<p>Hej Bo</p>", events: events, spare: spare)
        try await editor.world("""
            const text = document.querySelector("p").firstChild;
            const range = document.createRange();
            range.setStart(text, 4);
            range.setEnd(text, 6);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            """)
        editor.controller.apply(.bold)
        try await waitUntil { events.changes.last.map(Self.boldBo) == true }
        #expect(events.changes.last.map(Self.boldBo) == true)
        #expect(events.selections.last?.bold == true)
        editor.close()
    }

    /// What the editor sent the page without waiting has been run once `settle()` returns.
    @Test func settleReturnsOnceWhatWasSentHasRun() async throws {
        let editor = try await editor("<p>Hej</p>", events: RecordingEvents())
        editor.controller.replaceSignature(html: "<p>Eva</p>", addingWhenMissing: true)
        await editor.controller.settle()
        let html = try await editor.world("return document.body.innerHTML") as? String
        #expect(html?.contains("Eva") == true)
        editor.close()
    }

    private static func boldBo(_ change: EditorChange) -> Bool {
        change.html.contains("<b>Bo</b>") || change.html.contains("<strong>Bo</strong>")
    }

    @Test func theSignatureIsSwappedWhole() async throws {
        let events = RecordingEvents()
        let editor = try await editor(#"<p>Hej</p><div id="Signature">Bo</div>"#, events: events)
        try await editor.world("""
            const text = document.getElementById("Signature").firstChild;
            const range = document.createRange();
            range.setStart(text, 1);
            range.collapse(true);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            document.execCommand("insertText", false, "typed");
            """)
        editor.controller.replaceSignature(html: "<p>Eva</p>", addingWhenMissing: false)
        await editor.controller.settle()
        let html = try #require(await editor.controller.currentContent()).html
        #expect(html.contains(#"<div id="Signature"><p>Eva</p></div>"#))
        #expect(!html.contains("typed"))
        editor.close()

        let unsigned = try await self.editor("<p>Hej</p>", events: RecordingEvents())
        let before = try #require(await unsigned.controller.currentContent()).html
        unsigned.controller.replaceSignature(html: "<p>Eva</p>", addingWhenMissing: false)
        await unsigned.controller.settle()
        #expect(try #require(await unsigned.controller.currentContent()).html == before)
        unsigned.close()
    }

    /// The picture goes where the caret was, also once the selection has left the body (a picker
    /// took the focus).
    @Test func aPictureIsInsertedAtTheCaret() async throws {
        let editor = try await editor("<p>AB</p>", events: RecordingEvents())
        try await editor.selecting("""
            const range = document.createRange();
            range.setStart(document.querySelector("p").firstChild, 1);
            range.collapse(true);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            """)
        try await editor.selecting("getSelection().removeAllRanges();")
        editor.controller.insertPicture(contentID: "a@example.org")
        await editor.controller.settle()
        let html = try #require(await editor.controller.currentContent()).html
        #expect(html.contains(#"A<img src="cid:a@example.org">B"#))
        editor.close()
    }

    @Test func aPasteIsCleaned() async throws {
        let editor = try await editor("<p>Hej</p>", events: RecordingEvents())
        let pasted = #"<p>Kept text</p><script>alert(1)</script><img src="cid:x@example.org" onerror="alert(1)">"#
            + #"<iframe src="https://example.org/"></iframe><a href=" java&#9;script:alert(1)">a link</a>"#
            + #"<form action="https://example.org/"><input></form>"#
        try await editor.world(Self.paste, ["html": pasted])
        let html = try #require(await editor.controller.currentContent()).html
        #expect(html.contains("Kept text"))
        #expect(html.contains("a link"))
        for gone in ["<script", "onerror", "<iframe", "javascript", "<form", "<input"] {
            #expect(!html.lowercased().contains(gone), "\(gone)")
        }
        editor.close()
    }

    /// A picture pasted goes to the model as bytes and shows by the content id it gave.
    @Test func aPastedPictureGoesInline() async throws {
        let events = RecordingEvents()
        events.pastedIDs = ["p@example.org"]
        let editor = try await editor("<p>Hej</p>", events: events)
        try await editor.world(Self.paste, ["html": "", "png": Self.png])
        try await editor.until(#"<img src="cid:p@example.org">"#)
        #expect(events.pasted.map { $0.map(\.data) } == [[Data(base64Encoded: Self.png)]])
        editor.close()
    }

    /// A paste event as the pasteboard would send it, at the body's end: HTML, or a PNG file.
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

    private static let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="

    @Test func whiteSpaceIsNoContent() async throws {
        let blank = try await editor("&nbsp; <br> <p> </p><div><br></div>", events: RecordingEvents())
        #expect(try #require(await blank.controller.currentContent()).hasContent == false)
        blank.close()
        let picture = try await editor(#"<p><img src="cid:x@example.org"></p>"#, events: RecordingEvents())
        #expect(try #require(await picture.controller.currentContent()).hasContent == true)
        picture.close()
    }

    /// Twenty edits 50 ms apart on a 2 MB body: nothing is reported while they go on, and one report
    /// `interval` after the last holds every edit. The page's clock is the test's.
    @Test func typingReportsAtMostEvery300ms() async throws {
        let events = RecordingEvents()
        let large = "<p>" + String(repeating: "Lorem ipsum dolor sit amet. ", count: 75_000) + "</p><p>End</p>"
        let editor = try await editor(large, events: events)
        try await editor.stopClock()
        try await editor.world(Self.caretAtEnd)
        for edit in 0..<20 {
            try await editor.world(#"document.execCommand("insertText", false, " k" + n + ";");"#, ["n": edit])
            try await editor.advance(50)
        }
        await editor.controller.settle()
        #expect(events.changes.isEmpty, "no pause yet")
        try await editor.advance(EditorScript.interval - 50)
        try await waitUntil("the report after the pause") { !events.changes.isEmpty }
        await editor.controller.settle()
        #expect(events.changes.count == 1)
        let last = try #require(events.changes.last)
        #expect((0..<20).allSatisfy { last.html.contains(" k\($0);") })
        editor.close()
    }

    /// Focused before it was ever written in, the caret is at the top, above the signature.
    @Test func theFocusGoesToTheTop() async throws {
        let editor = try await editor(#"<div><br></div><div id="Signature">Anna</div>"#, events: RecordingEvents())
        editor.controller.focus()
        await editor.controller.settle()
        try await editor.world(#"document.execCommand("insertText", false, "Hej");"#)
        let html = try #require(await editor.controller.currentContent()).html
        let typed = try #require(html.range(of: "Hej"))
        let signature = try #require(html.range(of: "Signature"))
        #expect(typed.lowerBound < signature.lowerBound)
        editor.close()
    }

    /// A link with no text selected goes in at the caret, showing the text given; a selection is
    /// reported as one, so the bar asks for no text.
    @Test func aLinkGoesInWithItsText() async throws {
        let events = RecordingEvents()
        let editor = try await editor("<p>Se </p>", events: events)
        try await editor.world("""
            const range = document.createRange();
            range.selectNodeContents(document.querySelector("p"));
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            """)
        try await waitUntil { events.selections.last?.hasRange == true }
        #expect(events.selections.last?.hasRange == true)
        try await editor.world("getSelection().collapseToEnd();")
        try await waitUntil { events.selections.last?.hasRange == false }
        editor.controller.apply(.link(URL(string: "https://example.org/a"), text: "sidan"))
        await editor.controller.settle()
        let html = try #require(await editor.controller.currentContent()).html
        #expect(html.contains(#"<a href="https://example.org/a">sidan</a>"#))
        editor.close()
    }

    /// The body read before the owner changed it says so, so the model keeps the one it started
    /// with; read right after typing, before the change is reported, it carries the typing.
    @Test func aBodyReadSaysWhetherItWasEdited() async throws {
        let events = RecordingEvents()
        let editor = try await editor("<p>Hej</p>", events: events)
        try await editor.stopClock()
        #expect(try #require(await editor.controller.currentContent()).edited == false)
        try await editor.world("""
            const range = document.createRange();
            range.selectNodeContents(document.querySelector("p"));
            range.collapse(false);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            document.execCommand("insertText", false, " Bo");
            """)
        let read = try #require(await editor.controller.currentContent())
        #expect(events.changes.isEmpty, "read before the change was reported")
        #expect(read.edited)
        #expect(read.html.contains("Hej Bo"))
        editor.close()
    }

    /// The editor going (a window closed) reads the page once more and hands what it holds over, so
    /// what was typed since the last report is not lost with it.
    @Test func anEditorGoingHandsOverItsLastTyping() async throws {
        let events = RecordingEvents()
        let editor = try await editor("<p>Hej</p>", events: events)
        try await editor.world("""
            const range = document.createRange();
            range.selectNodeContents(document.querySelector("p"));
            range.collapse(false);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            document.execCommand("insertText", false, " Bo");
            """)
        editor.controller.dismantle()
        let last = try #require(events.going)
        let read = try #require(await last.value)
        #expect(read.edited)
        #expect(read.html.contains("Hej Bo"))
        editor.close()
    }

    /// A touch before the page has loaded lands on nothing: the body takes the focus once it has.
    @Test func aTouchBeforeTheLoadFocusesTheBodyOnceLoaded() async throws {
        let controller = EditorController(html: "<p>Hej</p>", allowRemote: false, pictures: [:], events: RecordingEvents())
        let webView = controller.makeWebView()
        controller.touched()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(webView)
        let editor = Editor(controller: controller, webView: webView, window: window)
        try await waitUntil { controller.loads == 1 }
        try await waitUntilAsync("the body focused") {
            (try? await editor.world("""
                const at = getSelection();
                return at.rangeCount > 0 && document.body.contains(at.anchorNode);
                """)) as? Bool == true
        }
        editor.close()
    }

    /// Send reads the editor first. Before its page has loaded nothing can have been typed in it, so
    /// the reading answers at once with nothing typed, never waiting for a page that may take seconds
    /// (WebKit's page process starting on a busy phone).
    @Test func readingBeforeTheLoadAnswersAtOnceWithNothingTyped() async throws {
        let controller = EditorController(html: "<p>Hej</p>", allowRemote: false, pictures: [:], events: RecordingEvents())
        let webView = controller.makeWebView()
        let read = await controller.currentContent()
        #expect(read == nil)
        #expect(controller.loads == 0, "answered without waiting for the page")
        webView.stopLoading()
    }

    @Test func theEditorComesBackAfterItsProcessEnds() async throws {
        let events = RecordingEvents()
        let editor = try await editor("<p>Hej</p>", events: events)
        try await editor.world("""
            const range = document.createRange();
            range.selectNodeContents(document.querySelector("p"));
            range.collapse(false);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            document.execCommand("insertText", false, " Bo");
            """)
        try await waitUntil { events.changes.last?.html.contains("Hej Bo") == true }
        try #require(events.changes.last?.html.contains("Hej Bo") == true)
        editor.controller.webViewWebContentProcessDidTerminate(editor.webView)
        try await waitUntil { editor.controller.loads == 2 }
        #expect(editor.controller.loads == 2)
        let shown = try await editor.webView.evaluateJavaScript("document.body.innerHTML") as? String
        #expect(shown?.contains("Hej Bo") == true)
        editor.close()
    }

    /// The page's process ending now and then is met each time; only one that keeps ending within
    /// a short while is given up.
    @Test func theEditorIsGivenUpOnlyWhenItsProcessKeepsEnding() async throws {
        var unavailable = 0
        let editor = try await editor("<p>Hej</p>", events: RecordingEvents(), onUnavailable: { unavailable += 1 })
        let clock = EditorTestClock()
        editor.controller.now = { clock.now }
        for _ in 0..<6 {
            editor.controller.webViewWebContentProcessDidTerminate(editor.webView)
            clock.now += 31
        }
        #expect(unavailable == 0)
        for _ in 0..<4 {
            editor.controller.webViewWebContentProcessDidTerminate(editor.webView)
            clock.now += 1
        }
        #expect(unavailable == 1)
        editor.close()
    }

    /// A message that started without a signature gets the one chosen at its end; the owner's is the
    /// first marked one outside a quote.
    @Test func aSignatureIsAddedOrSwappedOutsideTheQuote() async throws {
        let unsigned = try await editor("<p>Hej</p>", events: RecordingEvents())
        unsigned.controller.replaceSignature(html: "<p>Eva</p>", addingWhenMissing: true)
        await unsigned.controller.settle()
        #expect(try #require(await unsigned.controller.currentContent()).html.hasSuffix(#"<div id="Signature"><p>Eva</p></div>"#))
        unsigned.close()

        let quoted = try await editor(
            #"<p>Hej</p><blockquote><div id="Signature">Bo</div></blockquote><div id="Signature">Anna</div>"#,
            events: RecordingEvents())
        quoted.controller.replaceSignature(html: "<p>Eva</p>", addingWhenMissing: false)
        await quoted.controller.settle()
        let html = try #require(await quoted.controller.currentContent()).html
        #expect(html.contains(#"<blockquote><div id="Signature">Bo</div></blockquote><div id="Signature"><p>Eva</p></div>"#))
        quoted.close()
    }

    /// Text copied from an app carries that app's appearance: white text on a dark background in dark
    /// mode, black on white in light. A paste drops those neutral colours, so the message shows on a
    /// light or a dark background alike and never white on white (#225), and keeps every other colour
    /// and style.
    @Test func aPasteLosesTheAppearanceOfTheAppItCameFrom() async throws {
        let editor = try await editor("<div>Hej</div>", events: RecordingEvents())
        let pasted = #"<div style="color: rgb(255, 255, 255); background-color: rgb(28, 28, 30);">"#
            + #"<span style="color: #f2f2f7; font-weight: bold;">Mörk</span> "#
            + #"<font color="white">Vit</font> <span style="color: rgb(200, 0, 0);">Röd</span> "#
            + #"<span style="background: #1c1c1e;">Bakgrund</span> "#
            + #"<span style="background-color: rgb(255, 230, 0);">Markerad</span></div>"#
            + #"<p style="color: rgb(0, 0, 0); background-color: rgb(255, 255, 255);">Ljus</p>"#
            + #"<p style="color: #333333;">Grå</p>"#
        try await editor.world(Self.paste, ["html": pasted])
        let html = try #require(await editor.controller.currentContent()).html.lowercased()
        let gone = ["255, 255, 255", "#f2f2f7", "242, 242, 247", "\"white\"", "28, 28, 30", "#1c1c1e",
                    "rgb(0, 0, 0)", "#333333", "51, 51, 51"]
        for gone in gone {
            #expect(!html.contains(gone), "\(gone)")
        }
        #expect(html.contains("bold"))
        #expect(html.contains("rgb(200, 0, 0)"))
        #expect(html.contains("rgb(255, 230, 0)"))
        for text in ["mörk", "vit", "röd", "bakgrund", "markerad", "ljus", "grå"] {
            #expect(html.contains(text), "\(text)")
        }
        editor.close()
    }

    /// A paste loses its ids (the signature's marker is the owner's own), and text with no HTML goes
    /// in as text.
    @Test func aPasteKeepsNoIDAndTextStaysText() async throws {
        let editor = try await editor("<div>Hej</div><div><br></div>", events: RecordingEvents())
        try await editor.world(Self.paste, ["html": #"<div id="Signature">Bo</div><div id="x">Eva</div><p id="y">Ek</p>"#])
        try await editor.world(Self.paste, ["html": "", "text": "<b>fet</b>"])
        let html = try #require(await editor.controller.currentContent()).html
        #expect(html.contains("Bo"))
        #expect(!html.contains("id="))
        #expect(html.contains("&lt;b&gt;fet"))
        editor.close()
    }

    /// A picture from the web pasted where such pictures are allowed is fetched by the app and goes
    /// in as the message's own: a message embeds its pictures rather than linking to them.
    /// In a view made new or one made ahead alike.
    @Test(arguments: [false, true]) func aPastedRemotePictureGoesInAsTheMessagesOwn(spare: Bool) async throws {
        let events = RecordingEvents()
        let editor = try await editor("<p>Hej</p>", events: events, allowRemote: true, spare: spare)
        try await editor.world(Self.paste, ["html": #"<p>Se</p><img src="https://example.org/a.png">"#])
        let html = try await editor.until(#"<img src="cid:0@example.org">"#)
        #expect(events.fetched == [[try #require(URL(string: "https://example.org/a.png"))]])
        #expect(!html.contains("https://example.org/a.png"))
        editor.close()
    }

    /// Where pictures from the web are not allowed, a pasted one is never fetched: it is left out,
    /// and the rest of the paste goes in.
    /// In a view made new or one made ahead alike.
    @Test(arguments: [false, true]) func aPastedRemotePictureIsNotFetchedWherePicturesAreNotAllowed(spare: Bool)
        async throws
    {
        let events = RecordingEvents()
        let editor = try await editor("<p>Hej</p>", events: events, allowRemote: false, spare: spare)
        try await editor.world(Self.paste, ["html": #"<p>Se</p><img src="https://example.org/a.png">"#])
        try await waitUntil { events.changes.last?.html.contains("Se") == true }
        await editor.controller.settle()
        #expect(events.fetched.isEmpty)
        let html = try #require(await editor.controller.currentContent()).html
        #expect(html.contains("Se"))
        #expect(!html.contains("<img"))
        editor.close()
    }

    /// A pasted picture whose address can't be read takes no other picture's place.
    @Test func anUnreadablePastedAddressTakesNoOtherPicturesPlace() async throws {
        let events = RecordingEvents()
        let editor = try await editor("<p>Hej</p>", events: events, allowRemote: true)
        let pasted = #"<p>Se</p><img src="https://[x"><img src="https://example.org/b.png">"#
        try await editor.world(Self.paste, ["html": pasted])
        // The fake gives each address its own id, by its place among the addresses asked.
        let html = try await editor.until(#"<img src="cid:1@example.org">"#)
        #expect(!html.contains("cid:0@example.org"))
        editor.close()
    }

    /// A picture dropped goes in the text, a file that is no picture is attached.
    @Test func aDroppedPictureGoesInlineAndAFileIsAttached() async throws {
        let events = RecordingEvents()
        events.pastedIDs = ["p@example.org"]
        let editor = try await editor("<p>Hej</p>", events: events)
        try await editor.world("""
            const data = new DataTransfer();
            const bytes = Uint8Array.from(atob(png), (c) => c.charCodeAt(0));
            data.items.add(new File([bytes], "a.png", { type: "image/png" }));
            data.items.add(new File([new Uint8Array([37, 80, 68, 70])], "a.pdf", { type: "application/pdf" }));
            const box = document.querySelector("p").getBoundingClientRect();
            document.body.dispatchEvent(new DragEvent("drop", { dataTransfer: data, clientX: box.right - 1,
              clientY: box.top + box.height / 2, bubbles: true, cancelable: true }));
            """, ["png": Self.png])
        try await waitUntil { !events.dropped.isEmpty && !events.pasted.isEmpty }
        try await editor.until(#"<img src="cid:p@example.org">"#)
        #expect(events.pasted.map { $0.map(\.data) } == [[Data(base64Encoded: Self.png)]])
        #expect(events.dropped == [[EditorMessage.DroppedFile(name: "a.pdf", type: "application/pdf", data: Data([37, 80, 68, 70]))]])
        editor.close()
    }

    /// Files dropped go to the app one at a time, so a large drop is never held whole at once.
    @Test func droppedFilesGoOneAtATime() async throws {
        let events = RecordingEvents()
        events.pastedIDs = ["p@example.org", "q@example.org"]
        let editor = try await editor("<p>Hej</p>", events: events)
        try await editor.world("""
            const data = new DataTransfer();
            const bytes = Uint8Array.from(atob(png), (c) => c.charCodeAt(0));
            data.items.add(new File([bytes], "a.png", { type: "image/png" }));
            data.items.add(new File([bytes], "b.png", { type: "image/png" }));
            data.items.add(new File([new Uint8Array([1])], "a.bin", { type: "application/octet-stream" }));
            data.items.add(new File([new Uint8Array([2])], "b.bin", { type: "application/octet-stream" }));
            const box = document.querySelector("p").getBoundingClientRect();
            document.body.dispatchEvent(new DragEvent("drop", { dataTransfer: data, clientX: box.right - 1,
              clientY: box.top + box.height / 2, bubbles: true, cancelable: true }));
            """, ["png": Self.png])
        try await waitUntil { events.dropped.count == 2 }
        let html = try await editor.until("cid:q@example.org")
        #expect(events.pasted.map(\.count) == [1, 1])
        #expect(events.dropped.map { $0.map(\.name) } == [["a.bin"], ["b.bin"]])
        #expect(html.contains("cid:p@example.org"))
        editor.close()
    }

    /// A blob: picture that got in some other way is read before the body is, and goes as a cid: one.
    @Test func aBlobPictureIsReportedAsTheMessagesOwn() async throws {
        let events = RecordingEvents()
        events.pastedIDs = ["b@example.org"]
        let editor = try await editor("<p>Hej</p>", events: events)
        try await editor.world("""
            const bytes = Uint8Array.from(atob(png), (c) => c.charCodeAt(0));
            const url = URL.createObjectURL(new Blob([bytes], { type: "image/png" }));
            document.body.insertAdjacentHTML("beforeend", '<img src="' + url + '">');
            """, ["png": Self.png])
        let html = try #require(await editor.controller.currentContent()).html
        #expect(html.contains(#"<img src="cid:b@example.org">"#))
        #expect(!html.contains("blob:"))
        editor.close()
    }

    /// The first keystroke is told at once, before the body is reported.
    @Test func theFirstKeystrokeIsToldAtOnce() async throws {
        let events = RecordingEvents()
        let editor = try await editor("<p>Hej</p>", events: events)
        try await editor.stopClock()
        try await editor.world(Self.caretAtEnd + #"document.execCommand("insertText", false, " Bo");"#)
        await editor.controller.settle()
        #expect(events.edits == 1)
        #expect(events.changes.isEmpty)
        editor.close()
    }

    /// Typing on without a pause is still reported, at most every two seconds: thirty keys 100 ms
    /// apart are reported once at two seconds and once after the pause. The page's clock is the test's.
    @Test func typingOnIsReportedEveryTwoSeconds() async throws {
        let events = RecordingEvents()
        let editor = try await editor("<p>Hej</p>", events: events)
        try await editor.stopClock()
        try await editor.world(Self.caretAtEnd)
        for _ in 0..<30 {
            try await editor.world(#"document.execCommand("insertText", false, "k");"#)
            try await editor.advance(100)
        }
        try await waitUntil("reported while typing") { !events.changes.isEmpty }
        await editor.controller.settle()
        #expect(events.changes.count == 1)
        try await editor.advance(EditorScript.interval)
        try await waitUntil("reported after the pause") { events.changes.count > 1 }
        await editor.controller.settle()
        #expect(events.changes.count == 2)
        #expect(events.changes.last?.html.contains(String(repeating: "k", count: 30)) == true)
        editor.close()
    }

    private static let caretAtEnd = """
        const range = document.createRange();
        range.selectNodeContents(document.body.lastChild);
        range.collapse(false);
        getSelection().removeAllRanges();
        getSelection().addRange(range);
        """
}

@MainActor private struct Editor {
    let controller: EditorController
    let webView: EditorWebView
    let window: NSWindow

    /// Runs `body` in the editor's world.
    @discardableResult
    func world(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: EditorConfiguration.world)
    }

    /// Runs `body`, which changes the selection, and returns once the page has handled the change:
    /// the script's own listener, added first, runs before the one counted here.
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

    /// Puts the editor's world on a clock the test moves (`advance`): the script's timers wait for it,
    /// never for real time.
    func stopClock() async throws {
        try await world("""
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

    /// Moves the editor's clock on by `milliseconds`, running each timer that comes due, in order.
    func advance(_ milliseconds: Int) async throws {
        try await world("await outwrightTestAdvance(by)", ["by": milliseconds])
    }

    func close() {
        controller.dismantle()
        window.close()
    }
}

@MainActor private final class RecordingEvents: ComposeEditorEvents {
    var changes: [EditorChange] = []
    var edits = 0
    var selections: [EditorSelection] = []
    var pasted: [[EditorMessage.PastedPicture]] = []
    var pastedIDs: [String] = []
    var dropped: [[EditorMessage.DroppedFile]] = []
    var fetched: [[URL]] = []
    var going: Task<EditorChange?, Never>?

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
#endif
