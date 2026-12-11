// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing
import WebKit

@testable import OutwrightUI

@MainActor @Suite struct ReadingConfigurationTests {
    private func rules(_ json: String) throws -> [[String: Any]] {
        let parsed = try JSONSerialization.jsonObject(with: Data(json.utf8))
        return try #require(parsed as? [[String: Any]])
    }

    @Test func lockedConfigurationBlocksEverything() throws {
        let handler = CIDSchemeHandler(pictures: [:])
        let configuration = ReadingConfiguration.make(allowRemote: false, cidHandler: handler)
        #expect(configuration.defaultWebpagePreferences.allowsContentJavaScript == false)
        #expect(configuration.preferences.javaScriptCanOpenWindowsAutomatically == false)
        #expect(configuration.websiteDataStore.isPersistent == false)
        #expect(configuration.urlSchemeHandler(forURLScheme: "cid") != nil)

        let blocking = try rules(ReadingConfiguration.blockAllRules)
        #expect(blocking.count == 1)
        let trigger = try #require(blocking.first?["trigger"] as? [String: Any])
        let action = try #require(blocking.first?["action"] as? [String: Any])
        #expect(trigger["url-filter"] as? String == ".*")
        #expect(trigger.count == 1, "no resource-type or domain narrows it: every resource is blocked")
        #expect(action["type"] as? String == "block")
    }

    /// Every reader shares one data store, so WebKit runs them in one process that is already up
    /// (the warm-up's) instead of starting one for each message opened; it keeps nothing on disk.
    @Test func readersShareOneDataStore() {
        let first = ReadingConfiguration.make(allowRemote: false, cidHandler: CIDSchemeHandler(pictures: [:]))
        let second = ReadingConfiguration.make(allowRemote: true, cidHandler: CIDSchemeHandler(pictures: [:]))
        #expect(first.websiteDataStore === second.websiteDataStore)
        #expect(first.websiteDataStore.isPersistent == false)
    }

    /// The shared store takes no cookies, and a page is loaded only once it refuses them: a remote
    /// picture in one message can't set one that a picture in the next message sends back to the
    /// same server.
    @Test func readersTakeNoCookies() async {
        let configuration = ReadingConfiguration.make(allowRemote: true, cidHandler: CIDSchemeHandler(pictures: [:]))
        let store = configuration.websiteDataStore.httpCookieStore
        typealias Policy = WKHTTPCookieStore.CookiePolicy
        let policy = await withCheckedContinuation { (done: CheckedContinuation<Policy, Never>) in
            ReadingConfiguration.whenCookiesRefused {
                Task { @MainActor in done.resume(returning: await store.cookiePolicy) }
            }
        }
        #expect(policy == .disallow)
    }

    /// What a page left in the shared store is gone once the readers forget it. (A reader runs no
    /// script; this page of the test's own does, to leave something without a network.) The store is
    /// the whole process's: other tests' readers add to it and forget it while this one runs, so it
    /// looks only at its own site's records, and loads again when another test forgot them first.
    @Test func forgettingEmptiesTheSharedStore() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = ReadingConfiguration.dataStore
        let webView = WKWebView(frame: .zero, configuration: configuration)
        let site = "forgetting-test.example"
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        func left() async -> Bool {
            await ReadingConfiguration.dataStore.dataRecords(ofTypes: types).contains { $0.displayName == site }
        }
        var stored = false
        for _ in 0..<5 where !stored {
            let loaded = PageLoaded()
            webView.navigationDelegate = loaded
            webView.loadHTMLString(
                "<script>localStorage.setItem('seen', 'yes')</script>", baseURL: URL(string: "https://\(site)/"))
            try await loaded.wait()
            stored = await left()
        }
        #expect(stored)

        await ReadingConfiguration.forget()
        #expect(await !left())
    }

    /// The filters of every exception after the first rule (which blocks everything).
    private func exceptions(_ json: String) throws -> [String] {
        let list = try rules(json)
        #expect(list.first?["action"] as? [String: String] == ["type": "block"])
        return try list.dropFirst().map { rule in
            #expect((rule["action"] as? [String: String])?["type"] == "ignore-previous-rules")
            let trigger = try #require(rule["trigger"] as? [String: Any])
            return try #require(trigger["url-filter"] as? String)
        }
    }

    /// A content rule list blocks custom schemes too, so the message's own attached pictures and
    /// the pictures written into it (PNG, JPEG, GIF, WebP) get exceptions, and nothing else does.
    @Test func lockedRulesLetOnlyAttachedAndWrittenInPicturesThrough() throws {
        let filters = try exceptions(ReadingConfiguration.rules(allowRemote: false))
        let matches = { (url: String) in
            filters.contains { url.range(of: $0, options: .regularExpression) != nil }
        }
        #expect(matches("cid:logo@example.org"))
        for type in ["png", "jpeg", "gif", "webp"] {
            #expect(matches("data:image/\(type);base64,AAAA"))
        }
        #expect(!matches("data:image/svg+xml;base64,AAAA"))
        #expect(!matches("data:text/html,<b>x</b>"))
        #expect(!matches("https://img.example.org/a.png"))
    }

    @Test func allowingRemoteLetsOnlyImagesThrough() throws {
        let allowing = try rules(ReadingConfiguration.rules(allowRemote: true))
        let remote = try #require(allowing.first { rule in
            ((rule["trigger"] as? [String: Any])?["url-filter"] as? String)?.contains("https?") == true
        })
        let trigger = try #require(remote["trigger"] as? [String: Any])
        #expect(trigger["resource-type"] as? [String] == ["image"])
        #expect(try exceptions(ReadingConfiguration.rules(allowRemote: true)).count
            == (try exceptions(ReadingConfiguration.rules(allowRemote: false)).count) + 1)
    }

    /// The rule lists compile: a list that doesn't leaves the message unshown (fail closed).
    @Test(arguments: [false, true]) func ruleListsCompile(allowRemote: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try #require(WKContentRuleListStore(url: folder))
        let list = try await store.compileContentRuleList(
            forIdentifier: "test", encodedContentRuleList: ReadingConfiguration.rules(allowRemote: allowRemote))
        #expect(list != nil)
    }

    @Test func pageLeavesOutTheMessagesLinksAndMetaDirectives() {
        let html = #"""
            <LINK rel="preconnect" href="https://t.example.org"><link rel=dns-prefetch href=//t.example.org/>
            <meta http-equiv="refresh" content="0;url=https://t.example.org"><Meta HTTP-EQUIV=Refresh content=1>
            <p title="a > b">Hej</p><linkage>stays</linkage>
            """#
        let page = ReadingConfiguration.page(html: html, allowRemote: false).lowercased()
        let own = ReadingConfiguration.page(html: "", allowRemote: false).lowercased()
        // Only the page's own meta tags are tags; the message's are text.
        #expect(page.components(separatedBy: "<meta").count == own.components(separatedBy: "<meta").count)
        #expect(!page.contains("<link rel"))
        #expect(page.contains(#"<p title="a > b">hej</p>"#))
        #expect(page.contains("<linkage>stays</linkage>"))
        #expect(page.contains("content-security-policy"))
    }

    @Test func pageForbidsScriptsAndRemoteLoadsUntilAllowed() {
        let locked = ReadingConfiguration.page(html: "<p>Hej</p>", allowRemote: false)
        let open = ReadingConfiguration.page(html: "<p>Hej</p>", allowRemote: true)
        #expect(locked.contains("script-src 'none'"))
        #expect(locked.contains("img-src cid: data:;"))
        #expect(open.contains("img-src cid: data: http: https:;"))
        #expect(locked.contains("<p>Hej</p>"))
        #expect(locked.contains(#"<meta http-equiv="x-dns-prefetch-control" content="off">"#))
    }

    @Test func remotePicturesAreNoticed() {
        #expect(RemoteContent.mentionsRemote(#"<img src="https://img.example.org/a.png">"#))
        #expect(RemoteContent.mentionsRemote(#"<td background='http://x.example.org/b.gif'>"#))
        #expect(RemoteContent.mentionsRemote(#"<div style="background:url( https://x.example.org/c.png)">"#))
        #expect(RemoteContent.mentionsRemote(#"<img SRC=//x.example.org/d.png>"#))
        #expect(RemoteContent.mentionsRemote(#"<img src="https:/x.example.org/e.png">"#))
        #expect(RemoteContent.mentionsRemote(#"<img src='HTTP:/x.example.org/f.png'>"#))
        #expect(RemoteContent.mentionsRemote(#"<img src="//x.example.org/g.png">"#))
        #expect(RemoteContent.mentionsRemote(#"<img srcset="cid:a@example.org 1x, https://x.example.org/h.png 2x">"#))
        #expect(RemoteContent.mentionsRemote(#"<IMG SRCSET="cid:a@example.org 1x,//x.example.org/i.png 2x">"#))
        #expect(!RemoteContent.mentionsRemote(#"<img src="cid:logo@example.org"> <a href="https://example.org">"#))
        #expect(!RemoteContent.mentionsRemote(#"<img srcset="cid:a@example.org 1x, data:image/png;base64,AA 2x">"#))
    }

    @Test func linksOpenOnlyForSafeSchemes() throws {
        for text in ["https://example.org", "http://example.org", "mailto:bo@example.org", "tel:+4612345"] {
            #expect(LinkPolicy.isOpenable(try #require(URL(string: text))))
        }
        for text in ["javascript:alert(1)", "file:///etc/passwd", "cid:x", "ftp://example.org", "data:text/html,x"] {
            #expect(!LinkPolicy.isOpenable(try #require(URL(string: text))))
        }
    }

    @Test func cidHandlerFindsInlineAttachmentsByContentID() {
        let logo = CIDPicture(type: "image/png", data: Data([1, 2, 3]))
        let handler = CIDSchemeHandler(pictures: [CIDSchemeHandler.normalize("<logo@example.org>"): logo])
        #expect(handler.picture(for: URL(string: "cid:logo@example.org"))?.data == Data([1, 2, 3]))
        #expect(handler.picture(for: URL(string: "cid:other@example.org")) == nil)
    }

    @Test func contentIDsMatchWhateverTheirCaseAndEscaping() {
        let plain = CIDSchemeHandler.normalize("<Logo.Part@Example.org>")
        #expect(CIDSchemeHandler.normalize("cid:logo.part@example.org") == plain)
        #expect(CIDSchemeHandler.normalize("CID:Logo.Part%40Example.org") == plain)
        #expect(CIDSchemeHandler.normalize("  <logo.part@example.org>  ") == plain)
        #expect(CIDSchemeHandler.normalize("cid:other@example.org") != plain)
    }

    @Test func htmlAndMarkupAttachmentsStayOutOfQuickLook() {
        func attachment(_ name: String, _ type: String) -> MailAttachmentData {
            MailAttachmentData(name: name, type: type, data: Data())
        }
        #expect(AttachmentFiles.presentation(attachment("a.html", "text/html")) == .lockedWeb)
        #expect(AttachmentFiles.presentation(attachment("a.HTM", "application/octet-stream")) == .lockedWeb)
        #expect(AttachmentFiles.presentation(attachment("logo.svg", "image/svg+xml")) == .text)
        #expect(AttachmentFiles.presentation(attachment("x.bin", "image/svg+xml")) == .text)
        #expect(AttachmentFiles.presentation(attachment("feed.xml", "application/xml")) == .text)
        #expect(AttachmentFiles.presentation(attachment("page.xhtml", "application/xhtml+xml")) == .text)
        let pdf = MailAttachmentData(name: "report.pdf", type: "application/pdf", data: AttachmentContentTests.pdf)
        #expect(AttachmentFiles.presentation(pdf) == .quickLook)
    }

    @Test func htmlByNameOrTypeNeverReachesQuickLook() {
        func shown(_ name: String, _ type: String = "application/octet-stream") -> AttachmentFiles.Presentation {
            AttachmentFiles.presentation(MailAttachmentData(name: name, type: type, data: AttachmentContentTests.pdf))
        }
        // What Quick Look would be handed decides, not the name as sent.
        #expect(shown("x.html ") == .lockedWeb)
        #expect(shown(String(repeating: "a", count: 115) + ".html" + String(repeating: "b", count: 20) + ".pdf")
            == .lockedWeb)
        #expect(shown("PAGE.HTML", "application/pdf") == .lockedWeb)
        for markup in ["a.htm", "a.shtml"] {
            #expect(shown(markup) == .lockedWeb, "\(markup)")
        }
        #expect(shown("r.pdf", "text/html") == .lockedWeb)
    }

    @Test func everyLinkAndMetaOpeningIsNeutralisedWhereverItStands() {
        let long = String(repeating: "x", count: 4_100)
        let cases = [
            #"<meta content="\#(long)" http-equiv=refresh content="0;url=https://t.example.org">"#,
            #"<p x=a"><link rel=preconnect href=https://t.example.org>"#,
            #"<p "><link rel=preconnect href=https://t.example.org>"#,
            #"<LINK rel=prefetch href=https://t.example.org><MeTa http-equiv=refresh>"#,
            #"<link rel=preload href="https://t.example.org/\#(long)"></link >"#,
        ]
        for html in cases {
            let page = ReadingConfiguration.withoutDirectives(html).lowercased()
            #expect(!page.contains("<link"))
            #expect(!page.contains("<meta"))
            #expect(!page.contains("</link"))
        }
        #expect(ReadingConfiguration.withoutDirectives("<linkage>stays</linkage>") == "<linkage>stays</linkage>")
    }

    /// A message never takes the focus by itself: every `autofocus` attribute is neutralised, however
    /// it is written, the way a browser reads the tag.
    @Test func noAutofocusSurvives() {
        let cases = [
            #"<input autofocus>"#, #"<INPUT AutoFocus value=x>"#, #"<textarea name=a autofocus=""></textarea>"#,
            "<button\tautofocus/>", #"<input/autofocus>"#, #"<select x="a>b" autofocus>"#,
            #"<input type="text"autofocus>"#, #"<input x" autofocus>"#, #"<input value=a'b autofocus>"#,
            #"<!-- <a title=" --><input autofocus>"#, #"<input autofocus=autofocus>"#,
            #"<!-- x --!><input autofocus> -->"#, #"<svg><style><b></b><input autofocus></style></svg>"#,
            #"<svg><title><input autofocus></title></svg>"#, #"<noscript><input autofocus></noscript>"#,
            #"<math><textarea><input autofocus></textarea></math>"#,
            #"<svg><p><![CDATA[><input autofocus>]]>"#, #"<svg><foreignObject><div><![CDATA[><input autofocus>]]>"#,
            #"<select><svg></select><![CDATA[><input autofocus>]]>"#,
            #"<svg></math><style><p><input autofocus></style>"#,
            #"<svg><foreignObject></svg></foreignObject><style><p><input autofocus>"#,
            #"<select><style><input autofocus></style>"#,
            #"<template><col><title></template><input autofocus>"#, #"<noembed><input autofocus></noembed>"#,
        ]
        for html in cases {
            let page = ReadingConfiguration.withoutAutofocus(html).lowercased()
            #expect(page.contains("x-autofocus"), "\(html) → \(page)")
            let left = page.replacingOccurrences(of: "x-autofocus", with: "")
                .replacingOccurrences(of: "=autofocus", with: "")
            #expect(!left.contains("autofocus"), "\(html) → \(page)")
        }
    }

    /// A long hostile message is rewritten in one pass: many tags, unclosed quotes, comments and
    /// text elements cost a bounded number of looks at each scalar, not a number growing with the
    /// length. Each part's bound is what the linear pass looks per scalar, with a margin under twice
    /// that: work growing with the square of the length breaks it, and so does the same work done
    /// twice over.
    @Test func theAutofocusRewriteIsLinear() {
        let linear: [(part: String, looks: Double)] = [
            ("<a autofocus ", 1.93), ("<b x=\"", 2.5), ("<!--", 4.5), ("<style>", 2.29), ("<svg>", 3.2), ("<", 6),
            ("--!>", 2), ("<![CDATA[", 2),
        ]
        for (part, looks) in linear {
            let html = Array(String(repeating: part, count: 200_000).unicodeScalars)
            var renamer = AttributeRenamer(html: html, names: ["autofocus", "contenteditable"])
            _ = renamer.run()
            #expect(Double(renamer.looks) <= looks * 1.5 * Double(html.count), "\(part): \(renamer.looks)")
        }
    }

    /// A message is read, not written: `contenteditable` is renamed wherever a tag carries it, inside a
    /// closed shadow root's template too, which no script can reach once laid out.
    @Test func noContentEditableSurvives() {
        for html in [
            #"<div contenteditable>x</div>"#, #"<P ContentEditable="true">x</P>"#,
            #"<div><template shadowrootmode="closed"><p contenteditable>x</p></template></div>"#,
        ] {
            let page = ReadingConfiguration.withoutAutofocus(html).lowercased()
            #expect(page.contains("x-contenteditable"), "\(html) → \(page)")
            #expect(!page.replacingOccurrences(of: "x-contenteditable", with: "").contains("contenteditable"), "\(html)")
        }
    }

    /// What is not an attribute name stays as it was: text, values quoted or not, comments, and the
    /// text inside a `textarea`, `title`, `style` or `script`.
    @Test func autofocusOutsideAnAttributeNameStays() {
        let kept = [
            #"<p title="autofocus">autofocus is a word</p><input data-autofocus autofocused>"#,
            #"<a href=https://example.org/autofocus>x</a><img src=/autofocus.png>"#,
            #"<p>a " autofocus</p>"#, #"<é autofocus> text"#, #"<!-- <input autofocus> -->"#,
            #"<textarea><input autofocus></textarea>"#, #"<title>x autofocus</title>"#,
            #"<style>a[autofocus] { color: red }</style>"#, #"<script>autofocus = "<input autofocus>"</script>"#,
            #"<plaintext>a</plaintext><b autofocus>"#,
        ]
        for html in kept {
            #expect(ReadingConfiguration.withoutAutofocus(html) == html, "\(html)")
        }
    }

    @Test func aNewslettersHeadTagsLeaveNoTextInTheBody() {
        let html = """
            <meta charset="utf-8"><META name="viewport" content="width=device-width">
            <link rel="stylesheet" href="https://t.example.org/s.css"><Link REL=icon href=/f.ico />
            <p>Nyheter</p>
            """
        let page = ReadingConfiguration.withoutDirectives(html).lowercased()
        for shown in ["<meta", "&lt;meta", "&lt;link", "<link", "</link"] {
            #expect(!page.contains(shown), "\(shown)")
        }
        #expect(page.contains("<p>nyheter</p>"))
    }

    /// #11: a picture the HTML names by `cid:` is shown in it (fetched for it) and not listed again,
    /// however the engine found it marked; a document it happens to name stays listed.
    @Test func aPictureNamedByCIDIsShownNotListed() {
        let message = MailMessage(
            id: "m1", html: #"<p>Hej <img src="cid:logo@example.org"> <a href="cid:avtal@example.org">avtalet</a></p>"#,
            attachments: [
                MailPart(index: 0, name: "logo.png", type: "image/png", size: 8, contentID: "<logo@example.org>"),
                MailPart(index: 1, name: "avtal.pdf", type: "application/pdf", size: 6, contentID: "avtal@example.org")
            ])
        var content = MessageContent(message)
        content.pictures[CIDSchemeHandler.normalize("logo@example.org")] = CIDPicture(type: "image/png", data: Data([1]))
        #expect(content.shownPictures == [CIDSchemeHandler.normalize("logo@example.org"), "avtal@example.org"])
        #expect(content.files.map(\.name) == ["avtal.pdf"])
    }

    /// A message's page is made away from the main actor, once for its content and look: the same
    /// asked again (its web view made anew, scrolled back) is not made again, another look is.
    @Test func testHTMLPreparedOnceOffMain() async {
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
        let pages = ReadingPages { html, remote, dark, adapts in
            made.note()
            return ReadingConfiguration.page(html: html, allowRemote: remote, dark: dark, adaptsColors: adapts)
        }
        let source = UUID()
        let look = ReadingPages.Key(source: source, allowRemote: false, dark: false, adaptsColors: true)
        async let first = pages.page("<p>Hej</p>", key: look)
        let second = await pages.page("<p>Hej</p>", key: look)
        #expect(await first == second)
        #expect(second.contains("Hej"))
        #expect(made.count == 1)
        #expect(!made.onMain)
        let dark = ReadingPages.Key(source: source, allowRemote: false, dark: true, adaptsColors: true)
        _ = await pages.page("<p>Hej</p>", key: dark)
        #expect(made.count == 2)
    }

    /// The pictures a message's HTML shows and whether it fetches from elsewhere are found once,
    /// when its content is made.
    @Test func theScansAreMadeWithTheContent() {
        let message = MailMessage(id: "m1", html: #"<img src="cid:a@example.org"><img src="https://example.org/x.png">"#)
        let content = MessageContent(message)
        #expect(content.shownPictures == ["a@example.org"])
        #expect(content.hasRemotePictures)
    }

    /// The calendar part the meeting card stands for is listed only without the card.
    @Test func theCalendarPartIsNotListedBesideTheMeetingCard() {
        let message = MailMessage(id: "m1", attachments: [
            MailPart(index: 0, name: "notes.txt", type: "text/plain", size: 1),
            MailPart(index: 1, name: "invite.ics", type: "text/calendar", size: 40, calendar: true)
        ])
        let content = MessageContent(message)
        #expect(content.files.map(\.name) == ["notes.txt", "invite.ics"])
        #expect(content.files(besideCard: true).map(\.name) == ["notes.txt"])
    }
}

@MainActor private final class PageLoaded: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, any Error>?
    private var done = false

    func wait() async throws {
        if done { return }
        try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        done = true
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) {
        done = true
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
