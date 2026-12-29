// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing
import WebKit

@testable import OutwrightUI

/// How a message's page is made and kept in the reading pane: the rules that lock it, the HTML
/// cleaned before it is shown, its colours in dark mode, what is told of its content, and the
/// small policies around the web view (layout, reveal, failure, navigation). One walk, as a
/// message goes from its HTML to the screen.
@MainActor @Suite struct ReadingRenderingScenarioTests {
    private func rules(_ json: String) throws -> [[String: Any]] {
        let parsed = try JSONSerialization.jsonObject(with: Data(json.utf8))
        return try #require(parsed as? [[String: Any]])
    }

    /// The url filters of every exception after the first rule, which blocks everything.
    private func exceptions(_ json: String) throws -> [String] {
        let list = try rules(json)
        #expect(list.first?["action"] as? [String: String] == ["type": "block"])
        return try list.dropFirst().map { rule in
            #expect((rule["action"] as? [String: String])?["type"] == "ignore-previous-rules")
            let trigger = try #require(rule["trigger"] as? [String: Any])
            return try #require(trigger["url-filter"] as? String)
        }
    }

    private func turned(_ css: String, as role: DarkColors.Role) throws -> RGBA {
        let text = try #require(DarkColors.turned(css, as: role))
        return try #require(RGBA(text))
    }

    private func luminance(_ color: RGBA) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }

    /// WCAG 2's contrast of a text colour on a background colour, both as turned for dark mode,
    /// translucent text seen blended with what is under it.
    private func contrast(text: String, on background: String) throws -> Double {
        let ink = try turned(text, as: .text)
        let paper = try turned(background, as: .background)
        func blend(_ top: Double, _ under: Double) -> Double { top * ink.alpha + under * (1 - ink.alpha) }
        let shown = RGBA(
            red: blend(ink.red, paper.red), green: blend(ink.green, paper.green), blue: blend(ink.blue, paper.blue))
        let (front, back) = (luminance(shown), luminance(paper))
        return (max(front, back) + 0.05) / (min(front, back) + 0.05)
    }

    @Test(.scenario) func aMessageFromItsHTMLToThePane() async throws {
        let sleeps = ManualSleeps()
        defer { sleeps.cancelAll() }

        try await step("the web view is locked: no script, no window, nothing stored, every resource blocked") {
            let configuration = ReadingConfiguration.make(allowRemote: false, cidHandler: CIDSchemeHandler(pictures: [:]))
            #expect(configuration.defaultWebpagePreferences.allowsContentJavaScript == false)
            #expect(configuration.preferences.javaScriptCanOpenWindowsAutomatically == false)
            #expect(configuration.websiteDataStore.isPersistent == false)
            #expect(configuration.urlSchemeHandler(forURLScheme: "cid") != nil)
            let blocking = try rules(ReadingConfiguration.blockAllRules)
            #expect(blocking.count == 1)
            let trigger = try #require(blocking.first?["trigger"] as? [String: Any])
            #expect(trigger.count == 1, "no resource type or domain narrows it: every resource is blocked")
            #expect((blocking.first?["action"] as? [String: Any])?["type"] as? String == "block")
            let other = ReadingConfiguration.make(allowRemote: true, cidHandler: CIDSchemeHandler(pictures: [:]))
            #expect(configuration.websiteDataStore === other.websiteDataStore, "the readers share one process")
        }
        try await step("the shared store takes no cookies") {
            let store = ReadingConfiguration.dataStore.httpCookieStore
            typealias Policy = WKHTTPCookieStore.CookiePolicy
            let policy = await withCheckedContinuation { (done: CheckedContinuation<Policy, Never>) in
                ReadingConfiguration.whenCookiesRefused {
                    Task { @MainActor in done.resume(returning: await store.cookiePolicy) }
                }
            }
            #expect(policy == .disallow)
        }
        try await step("only the attached and the written-in pictures are let through, remote ones when allowed") {
            let filters = try exceptions(ReadingConfiguration.rules(allowRemote: false))
            let matches = { (url: String) in filters.contains { url.range(of: $0, options: .regularExpression) != nil } }
            #expect(matches("cid:logo@example.org"))
            for type in ["png", "jpeg", "gif", "webp"] { #expect(matches("data:image/\(type);base64,AAAA")) }
            #expect(!matches("data:image/svg+xml;base64,AAAA"))
            #expect(!matches("data:text/html,<b>x</b>"))
            #expect(!matches("https://img.example.org/a.png"))
            let allowing = try rules(ReadingConfiguration.rules(allowRemote: true))
            let remote = try #require(allowing.first { rule in
                ((rule["trigger"] as? [String: Any])?["url-filter"] as? String)?.contains("https?") == true
            })
            #expect((remote["trigger"] as? [String: Any])?["resource-type"] as? [String] == ["image"])
            let more = try exceptions(ReadingConfiguration.rules(allowRemote: true)).count
            #expect(more == filters.count + 1)
        }
        try await step("both rule lists compile, or no message would be shown") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let store = try #require(WKContentRuleListStore(url: folder))
            for allowRemote in [false, true] {
                let list = try await store.compileContentRuleList(
                    forIdentifier: "test\(allowRemote)", encodedContentRuleList: ReadingConfiguration.rules(allowRemote: allowRemote))
                #expect(list != nil)
            }
        }
        try await step("the page forbids scripts and remote loads until allowed, and leaves out the message's own directives") {
            let locked = ReadingConfiguration.page(html: "<p>Hej</p>", allowRemote: false)
            let open = ReadingConfiguration.page(html: "<p>Hej</p>", allowRemote: true)
            #expect(locked.contains("script-src 'none'"))
            #expect(open.contains("img-src cid: data: http: https:;") && !locked.contains("http: https:"))
            let html = #"<LINK rel="preconnect" href="https://t.example.org"><Meta HTTP-EQUIV=Refresh content=1>"#
                + #"<p title="a > b">Hej</p><linkage>stays</linkage>"#
            let page = ReadingConfiguration.page(html: html, allowRemote: false).lowercased()
            let own = ReadingConfiguration.page(html: "", allowRemote: false).lowercased()
            #expect(page.components(separatedBy: "<meta").count == own.components(separatedBy: "<meta").count)
            #expect(!page.contains("<link rel"))
            #expect(page.contains(#"<p title="a > b">hej</p>"#) && page.contains("<linkage>stays</linkage>"))
        }
        try await step("a link or meta opening is neutralised wherever it stands, and head tags leave no text") {
            let long = String(repeating: "x", count: 4_100)
            for html in [
                #"<meta content="\#(long)" http-equiv=refresh content="0;url=https://t.example.org">"#,
                #"<p x=a"><link rel=preconnect href=https://t.example.org>"#,
                #"<LINK rel=prefetch href=https://t.example.org><MeTa http-equiv=refresh>"#,
                #"<link rel=preload href="https://t.example.org/\#(long)"></link >"#,
                #"<meta charset="utf-8"><Link REL=icon href=/f.ico /><p>Nyheter</p>"#,
            ] {
                let page = ReadingConfiguration.withoutDirectives(html).lowercased()
                for shown in ["<link", "<meta", "</link", "&lt;meta", "&lt;link"] { #expect(!page.contains(shown), "\(shown)") }
            }
            #expect(ReadingConfiguration.withoutDirectives("<linkage>stays</linkage>") == "<linkage>stays</linkage>")
        }
        try await step("no autofocus or contenteditable survives however it is written, and what is no attribute stays") {
            let asking = [
                #"<INPUT AutoFocus value=x>"#, "<button\tautofocus/>", #"<select x="a>b" autofocus>"#,
                #"<!-- <a title=" --><input autofocus>"#, #"<svg><style><b></b><input autofocus></style></svg>"#,
                #"<noscript><input autofocus></noscript>"#, #"<svg><p><![CDATA[><input autofocus>]]>"#,
                #"<template><col><title></template><input autofocus>"#,
            ]
            for html in asking {
                let page = ReadingConfiguration.withoutAutofocus(html).lowercased()
                #expect(page.contains("x-autofocus"), "\(html) → \(page)")
                let left = page.replacingOccurrences(of: "x-autofocus", with: "").replacingOccurrences(of: "=autofocus", with: "")
                #expect(!left.contains("autofocus"), "\(html) → \(page)")
            }
            for html in [
                #"<div contenteditable>x</div>"#, #"<P ContentEditable="true">x</P>"#,
                #"<div><template shadowrootmode="closed"><p contenteditable>x</p></template></div>"#,
            ] {
                let page = ReadingConfiguration.withoutAutofocus(html).lowercased()
                #expect(!page.replacingOccurrences(of: "x-contenteditable", with: "").contains("contenteditable"), "\(html)")
            }
            for html in [
                #"<p title="autofocus">autofocus is a word</p><input data-autofocus autofocused>"#, #"<p>a " autofocus</p>"#,
                #"<!-- <input autofocus> -->"#, #"<textarea><input autofocus></textarea>"#,
                #"<style>a[autofocus] { color: red }</style>"#, #"<plaintext>a</plaintext><b autofocus>"#,
            ] {
                #expect(ReadingConfiguration.withoutAutofocus(html) == html, "\(html)")
            }
        }
        try await step("the rewrite looks a bounded number of times at each scalar, whatever the hostile input") {
            let linear: [(part: String, looks: Double)] = [
                ("<a autofocus ", 1.93), ("<b x=\"", 2.5), ("<!--", 4.5), ("<style>", 2.29), ("<svg>", 3.2), ("<", 6),
                ("--!>", 2), ("<![CDATA[", 2),
            ]
            for (part, looks) in linear {
                let html = Array(String(repeating: part, count: 2_000).unicodeScalars)
                var renamer = AttributeRenamer(html: html, names: ["autofocus", "contenteditable"])
                _ = renamer.run()
                #expect(Double(renamer.looks) <= looks * 1.5 * Double(html.count), "\(part): \(renamer.looks)")
            }
        }
        try await step("remote pictures are noticed however they are written, cid and data ones are not") {
            for html in [
                #"<img src="https://img.example.org/a.png">"#, #"<td background='http://x.example.org/b.gif'>"#,
                #"<div style="background:url( https://x.example.org/c.png)">"#, #"<img SRC=//x.example.org/d.png>"#,
                #"<img src="https:/x.example.org/e.png">"#,
                #"<img srcset="cid:a@example.org 1x, https://x.example.org/h.png 2x">"#,
            ] {
                #expect(RemoteContent.mentionsRemote(html), "\(html)")
            }
            #expect(!RemoteContent.mentionsRemote(#"<img src="cid:logo@example.org"> <a href="https://example.org">"#))
            #expect(!RemoteContent.mentionsRemote(#"<img srcset="cid:a@example.org 1x, data:image/png;base64,AA 2x">"#))
        }
        try await step("only safe schemes open, and a content id is found whatever its case and escaping") {
            for text in ["https://example.org", "http://example.org", "mailto:bo@example.org", "tel:+4612345"] {
                let url = try #require(URL(string: text))
                #expect(LinkPolicy.isOpenable(url))
            }
            for text in ["javascript:alert(1)", "file:///etc/passwd", "cid:x", "ftp://example.org", "data:text/html,x"] {
                let url = try #require(URL(string: text))
                #expect(!LinkPolicy.isOpenable(url))
            }
            let logo = CIDPicture(type: "image/png", data: Data([1, 2, 3]))
            let handler = CIDSchemeHandler(pictures: [CIDSchemeHandler.normalize("<logo@example.org>"): logo])
            #expect(handler.picture(for: URL(string: "cid:logo@example.org"))?.data == Data([1, 2, 3]))
            #expect(handler.picture(for: URL(string: "cid:other@example.org")) == nil)
            let plain = CIDSchemeHandler.normalize("<Logo.Part@Example.org>")
            #expect(CIDSchemeHandler.normalize("CID:Logo.Part%40Example.org") == plain)
            #expect(CIDSchemeHandler.normalize("  <logo.part@example.org>  ") == plain)
            #expect(CIDSchemeHandler.normalize("cid:other@example.org") != plain)
        }
        try await step("in dark mode text stays readable on any background, a colour keeps its hue, a white page takes the app's") {
            let colours = ["#000000", "#ffffff", "#808080", "#ff0000", "#0000ff", "#ffff00", "#00ff00", "#666666"]
            for text in colours {
                for background in colours {
                    let ratio = try contrast(text: text, on: background)
                    #expect(ratio >= 4.5, "\(text) on \(background): \(ratio)")
                }
            }
            #expect(try contrast(text: "rgba(0, 0, 0, 0.6)", on: "#ffffff") >= 4.5)
            let white = try turned("white", as: .background)
            #expect(white == DarkColors.poles.background)
            let navy = try turned("navy", as: .text)
            #expect(navy.blue > navy.red && navy.blue > navy.green)
            let half = try turned("rgba(0, 0, 0, 0.5)", as: .background)
            #expect(half.alpha == 0.5)
        }
        try await step("colours change where they are written and nowhere else; the message's own dark rules stay") {
            let written = DarkColors.adapt(
                ##"<font color="#111111">a</font><table bgcolor=white><tr><td style="color: black; width: 3px">b</td>"##
                + "<style>p { background-color: #fff } @media screen { a:hover { color: #000; } }</style>")
            for turnedAway in ["#111111", "bgcolor=white", "color: black", "#fff }", "#000"] {
                #expect(!written.contains(turnedAway), "\(turnedAway)")
            }
            #expect(written.contains("width: 3px") && written.contains("@media screen { a:hover {"))
            let untouched = """
                <p id="black">Write #fff or red here.</p><a href="https://example.org/#000">x</a>
                <!-- color: #000 --><div style="font-family: Red; background: url(#000)"></div>
                <style>#fff, .black > p { width: 1px } @media (max-width: 600px) { a:hover { margin: 0 } }</style>
                """
            #expect(DarkColors.adapt(untouched) == untouched)
            let own = DarkColors.adapt(
                "<style>p { color: #191c1f } @media (prefers-color-scheme: dark) { p { color: #ffffff !important } }</style>")
            #expect(own.contains("color: #ffffff !important") && !own.contains("#191c1f"))
            let html = "<style>@media (prefers-color-scheme: dark) { p { color: #fff } }</style><p>a</p>"
            let asWritten = ReadingConfiguration.page(html: html, allowRemote: false, dark: true, adaptsColors: false)
            #expect(!asWritten.contains("prefers-color-scheme: dark"), "shown as written, the dark rules never apply")
        }
        try await step("a page is made once for its content and look, away from the main actor, and held pages are bounded") {
            final class Made: @unchecked Sendable {
                let lock = NSLock()
                var count = 0
                var onMain = false
                func note() {
                    lock.lock()
                    defer { lock.unlock() }
                    count += 1
                    if Thread.isMainThread { onMain = true }
                }
            }
            let made = Made()
            let pages = ReadingPages(held: 2) { html, remote, dark, adapts in
                made.note()
                return ReadingConfiguration.page(html: html, allowRemote: remote, dark: dark, adaptsColors: adapts)
            }
            func look(_ source: UUID, dark: Bool = false) -> ReadingPages.Key {
                ReadingPages.Key(source: source, allowRemote: false, dark: dark, adaptsColors: true)
            }
            let (one, two, three) = (UUID(), UUID(), UUID())
            async let first = pages.page("<p>Hej</p>", key: look(one))
            let second = await pages.page("<p>Hej</p>", key: look(one))
            #expect(await first == second && second.contains("Hej"))
            #expect(made.count == 1 && !made.onMain)
            _ = await pages.page("<p>Hej</p>", key: look(one, dark: true))
            #expect(made.count == 2, "another look is another page")
            _ = await pages.page("<p>Två</p>", key: look(two))
            #expect(made.count == 3)
            _ = await pages.page("<p>Tre</p>", key: look(three))
            _ = await pages.page("<p>Tre</p>", key: look(three))
            #expect(made.count == 4, "the held page is not made again")
            _ = await pages.page("<p>Hej</p>", key: look(one))
            #expect(made.count == 5, "the page asked for longest ago was let go")
        }
        try await step("what is told of a message's content: pictures shown or listed, scans made once, calendar part beside the card") {
            let message = MailMessage(
                id: "m1", html: #"<p>Hej <img src="cid:logo@example.org"> <a href="cid:avtal@example.org">avtalet</a></p>"#,
                attachments: [
                    MailPart(index: 0, name: "logo.png", type: "image/png", size: 8, contentID: "<logo@example.org>"),
                    MailPart(index: 1, name: "avtal.pdf", type: "application/pdf", size: 6, contentID: "avtal@example.org"),
                    MailPart(index: 2, name: "invite.ics", type: "text/calendar", size: 40, calendar: true),
                ])
            var content = MessageContent(message)
            #expect(content.shownPictures == [CIDSchemeHandler.normalize("logo@example.org"), "avtal@example.org"])
            content.pictures[CIDSchemeHandler.normalize("logo@example.org")] = CIDPicture(type: "image/png", data: Data([1]))
            #expect(content.files.map(\.name) == ["avtal.pdf", "invite.ics"], "a picture the HTML shows is not listed again")
            #expect(content.files(besideCard: true).map(\.name) == ["avtal.pdf"])
            let remote = MessageContent(MailMessage(
                id: "m2", html: #"<img src="cid:a@example.org"><img src="https://example.org/x.png">"#))
            #expect(remote.shownPictures == ["a@example.org"] && remote.hasRemotePictures)
        }
        try await step("a message's pictures fetched are the first few, and its header block is capped by fields and bytes") {
            let png = { (number: Int) in MailPart(index: number, name: "p\(number).png", type: "image/png", size: 4, contentID: "p\(number)@x") }
            let html = (0..<4).map { #"<img src="cid:p\#($0)@x">"# }.joined()
            let four = MailMessage(id: "m3", html: html, attachments: (0..<4).map(png))
            #expect(MessageContent(four).picturesToFetch.count == 4)
            #expect(MessageContent(four, pictureLimit: 3).picturesToFetch.map(\.index) == [0, 1, 2])
            let headers = (0..<5).map { MailHeaderField(name: "X-\($0)", value: "v") }
            let ordered = MessageContent(MailMessage(id: "m4", headers: headers))
            #expect(ordered.headerText == "X-0: v\nX-1: v\nX-2: v\nX-3: v\nX-4: v", "a line each, as they came")
            let capped = MessageContent(MailMessage(id: "m4", headers: headers), headerLimit: 3).headerText
            #expect(capped.split(separator: "\n").map(String.init) == ["X-0: v", "X-1: v", "X-2: v"])
            let long = MailMessage(id: "m5", headers: [MailHeaderField(name: "X", value: String(repeating: "a", count: 100))])
            let cut = MessageContent(long, headerLineBytes: 40).headerText
            #expect(cut.utf8.count == 40 + "…".utf8.count && cut.hasSuffix("…"))
            let marks = MailMessage(id: "m6", headers: [MailHeaderField(name: "X", value: "e" + String(repeating: "\u{301}", count: 100))])
            let kept = MessageContent(marks, headerLineBytes: 40).headerText
            #expect(kept.utf8.count <= 40 + "…".utf8.count && kept.hasSuffix("…"))
            #expect(kept.unicodeScalars.allSatisfy { $0 != "\u{FFFD}" }, "cut between scalars, never inside one")
        }
        try await step("the held header takes its height up to half the place, the body the rest, never less than none") {
            #expect(HeldLayout.heights(place: 800, needs: [40, 120, 1], holdsHeader: true) == [40, 120, 1, 639])
            #expect(HeldLayout.heights(place: 600, needs: [40, 900, 1], holdsHeader: true) == [40, 300, 1, 259])
            #expect(HeldLayout.heights(place: 600, needs: [40], holdsHeader: false) == [40, 560])
            #expect(HeldLayout.heights(place: 50, needs: [40, 30, 1], holdsHeader: true) == [40, 25, 1, 0])
            #expect(HeldLayout.heights(place: 600, needs: [.infinity, -5], holdsHeader: false) == [0, 0, 600])
        }
        try await step("a page is shown once whole, after the patience when it never says so, and again at once when uncovered") {
            let patience = Duration.seconds(3)
            let reveal = PageReveal(patience: patience, sleep: sleeps.sleep)
            reveal.made("m1", view: 1)
            #expect(!reveal.isShown("m1") && reveal.isFirstLoad("m1"))
            reveal.whole("m1", view: 1)
            #expect(reveal.isShown("m1") && !reveal.isFirstLoad("m1"))
            reveal.made("m2", view: 2)
            reveal.left("m1")
            #expect(!reveal.isShown("m2") && !reveal.isShown("m1"), "another page starts hidden")
            let waits = Task { await reveal.wait(for: "m2") }
            try await waitUntil("the patience started") { sleeps.count(patience) == 1 }
            sleeps.end(patience)
            await waits.value
            #expect(reveal.isShown("m2"), "a page that never says it is whole is shown after the patience")
            reveal.left("m2")
            #expect(!reveal.isShown("m2"))
            reveal.appeared("m2")
            #expect(reveal.isShown("m2"), "the same web view back in view shows at once")
            reveal.made("m3", view: 3)
            reveal.gaveUp("m3")
            #expect(reveal.isShown("m3"), "a page that cannot load is not left hidden")
        }
        try await step("a page opened again waits for its new view, and a word from an earlier view shows nothing") {
            let reveal = PageReveal(patience: .seconds(3), sleep: sleeps.sleep)
            reveal.made("m1", view: 1)
            reveal.appeared("m1")
            reveal.whole("m1", view: 1)
            reveal.left("m1")
            reveal.made("m1", view: 2)
            reveal.appeared("m1")
            #expect(!reveal.isShown("m1") && !reveal.isFirstLoad("m1"), "hidden, its height known: no spinner")
            reveal.whole("m1", view: 1)
            #expect(!reveal.isShown("m1"), "a late word from the earlier view is ignored")
            reveal.whole("m1", view: 2)
            #expect(reveal.isShown("m1"))
            reveal.made("m4", view: 4)
            reveal.appeared("m4")
            reveal.left("m4")
            reveal.appeared("m4")
            #expect(!reveal.isShown("m4"), "left before it was whole it stays hidden")
        }
        try await step("the patience of a page left behind shows nothing of the next") {
            let patience = Duration.seconds(5)
            let reveal = PageReveal(patience: patience, sleep: sleeps.sleep)
            reveal.made("a", view: 1)
            let first = Task { await reveal.wait(for: "a") }
            try await waitUntil("the first patience") { sleeps.count(patience) == 1 }
            reveal.made("b", view: 2)
            let second = Task { await reveal.wait(for: "b") }
            try await waitUntil("the second patience") { sleeps.count(patience) == 2 }
            sleeps.endOldest(patience)
            await first.value
            #expect(!reveal.isShown("b") && !reveal.isShown("a"))
            second.cancel()
        }
        try await step("a page the web view cannot start falls back to text; a cancelled one or one shown never does") {
            #expect(ReadingFailure.needsText(domain: NSURLErrorDomain, code: NSURLErrorCannotDecodeContentData, shown: false))
            #expect(ReadingFailure.needsText(domain: "WebKitErrorDomain", code: 101, shown: false))
            for shown in [false, true] {
                #expect(!ReadingFailure.needsText(domain: NSURLErrorDomain, code: NSURLErrorCancelled, shown: shown))
                #expect(!ReadingFailure.needsText(domain: "WebKitErrorDomain", code: 102, shown: shown))
            }
            #expect(!ReadingFailure.needsText(domain: NSURLErrorDomain, code: NSURLErrorCannotDecodeContentData, shown: true))
            #expect(ReadingFailure.afterTermination(shown: false, reloaded: false) == .showText)
            #expect(ReadingFailure.afterTermination(shown: true, reloaded: false) == .reload)
            #expect(ReadingFailure.afterTermination(shown: true, reloaded: true) == .showText)
            #expect(ReadingFailure.afterTermination(shown: false, reloaded: false, fromSpare: true) == .reload)
            #expect(ReadingFailure.afterTermination(shown: false, reloaded: true, fromSpare: true) == .showText)
        }
        try await step("the view loads its own page once while a load is due, hands a clicked link to the owner, cancels the rest") {
            let blank = URL(string: "about:blank")
            let link = try #require(URL(string: "https://example.org/offer"))
            #expect(ReadingNavigation.decide(
                url: blank, isOther: true, isMainFrame: true, linkActivated: false, allowsLoad: true) == .load)
            #expect(ReadingNavigation.decide(
                url: blank, isOther: true, isMainFrame: true, linkActivated: false, allowsLoad: false) == .cancel)
            #expect(ReadingNavigation.decide(
                url: blank, isOther: true, isMainFrame: false, linkActivated: false, allowsLoad: true) == .cancel)
            #expect(ReadingNavigation.decide(
                url: link, isOther: false, isMainFrame: true, linkActivated: true, allowsLoad: true) == .link(link))
            #expect(ReadingNavigation.decide(
                url: link, isOther: true, isMainFrame: true, linkActivated: false, allowsLoad: true) == .cancel)
            #expect(ReadingNavigation.decide(
                url: nil, isOther: false, isMainFrame: true, linkActivated: true, allowsLoad: true) == .cancel)
        }
    }
}
