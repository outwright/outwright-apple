// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import WebKit

/// The locked web view a message is shown in: no script, nothing kept, nothing fetched until the
/// owner chooses Download pictures, and then pictures only. The rule list is what blocks loads;
/// the page's own Content Security Policy and DNS-prefetch switch are a second layer, which is why
/// the view shows nothing of the HTML when the rule list can't be compiled.
public enum ReadingConfiguration {
    /// One rule: block every load of every kind.
    public static let blockAllRules = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#

    /// The message's own attached pictures (`cid:`), served from memory: a rule list blocks custom
    /// schemes too, so they need an exception of their own.
    static let attachedPictures = #"{"trigger":{"url-filter":"^cid:"},"action":{"type":"ignore-previous-rules"}}"#
    /// Pictures written into the message (`data:`), of the four kinds a message may show. (A rule's
    /// filter has no alternation, so one rule each.)
    static let writtenInPictures = ["png", "jpeg", "gif", "webp"].map { type in
        #"{"trigger":{"url-filter":"^data:image/"# + type + #"[;,]"},"action":{"type":"ignore-previous-rules"}}"#
    }
    /// Blobs: bytes already in the page's own process, never fetched. Only our scripts make them
    /// (the page's JavaScript is off); the compose editor's reads a pasted picture's bytes through
    /// one, which the rule list would otherwise block.
    static let inMemory = #"{"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}}"#
    /// Pictures on the web, once the owner allowed them.
    static let remotePictures =
        #"{"trigger":{"url-filter":"^https?://","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}"#

    /// Block everything but attached pictures and in-memory blobs; with remote pictures allowed,
    /// images over http and https too.
    public static func rules(allowRemote: Bool) -> String {
        let blockAll = String(blockAllRules.dropFirst().dropLast())
        let parts = [blockAll, attachedPictures, inMemory] + writtenInPictures + (allowRemote ? [remotePictures] : [])
        return "[" + parts.joined(separator: ",") + "]"
    }

    /// A name for a rule list that changes whenever its rules do (FNV-1a over the UTF-8, in hex).
    static func fingerprint(_ rules: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in rules.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    /// The one store every reader and the compose editor share, kept only in memory. (It shares
    /// data, not a process: every view gets a process of its own, which is why a page takes a view
    /// made ahead, `SpareWebViews`.) It takes no cookies, and what a message left in it (pictures in
    /// the cache, with the tags a server can recognise them by) is removed when its reader goes,
    /// so no message sees what another left.
    @MainActor static let dataStore = WKWebsiteDataStore.nonPersistent()
    @MainActor private static var refusing: Task<Void, Never>?
    @MainActor private static var cookiesAreRefused = false

    /// Runs `then` once the shared store refuses cookies: at once when it already does, so a page
    /// is loaded only after the refusal.
    @MainActor
    static func whenCookiesRefused(_ then: @escaping @MainActor () -> Void) {
        if cookiesAreRefused {
            then()
            return
        }
        let refusal = refuseCookies()
        Task { @MainActor in
            await refusal.value
            cookiesAreRefused = true
            then()
        }
    }

    @MainActor
    private static func refuseCookies() -> Task<Void, Never> {
        if let refusing { return refusing }
        let task = Task { @MainActor in await dataStore.httpCookieStore.setCookiePolicy(.disallow) }
        refusing = task
        return task
    }

    /// Removes everything the readers left in the shared store; returns once it is gone.
    @MainActor
    static func forget() async {
        await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    /// Puts `list` on `webView` in place of any rule list it had (a spare carries the list that
    /// allows no pictures from the web).
    @MainActor
    static func use(_ list: WKContentRuleList, on webView: WKWebView) {
        // The web view holds a copy of the configuration it was made with: the list goes on the
        // one it uses.
        let content = webView.configuration.userContentController
        content.removeAllContentRuleLists()
        content.add(list)
    }

    @MainActor
    public static func make(allowRemote: Bool, cidHandler: any WKURLSchemeHandler) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isFraudulentWebsiteWarningEnabled = false
        configuration.websiteDataStore = dataStore
        _ = refuseCookies()
        configuration.setURLSchemeHandler(cidHandler, forURLScheme: "cid")
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.suppressesIncrementalRendering = true
        PicturePlate.install(in: configuration)
        #if os(iOS)
        configuration.dataDetectorTypes = []
        configuration.allowsInlineMediaPlayback = false
        configuration.allowsPictureInPictureMediaPlayback = false
        #endif
        return configuration
    }

    /// The message's HTML with a policy in front: no script, no frames, no fonts, no fetches but
    /// pictures (attached ones always, remote ones once allowed), and a readable width. In dark mode
    /// its colours are turned for dark (`DarkColors`) and its pictures sit on a light plate, unless the
    /// owner chose to see it as written, which is on white.
    public static func page(html: String, allowRemote: Bool, dark: Bool = false, adaptsColors: Bool = true) -> String {
        let turned = dark && adaptsColors
        let scheme = turned ? "dark" : "light"
        let background = turned ? DarkColors.pageStyle : dark ? "html { background: #fff; }" : ""
        // On the Mac the page is as tall as its content and the pane around it scrolls: it never
        // scrolls itself up and down, and only the page itself scrolls (sideways, for a message
        // wider than the pane). Written on the elements themselves, which outranks any rule of the
        // message's own. The phone reads its height from the web view's scroll view, which this
        // would stop.
        #if os(macOS)
        let rootStyle = #" style="overflow-x: auto !important; overflow-y: hidden !important""#
        let bodyStyle = #" style="overflow: visible !important""#
        #else
        let rootStyle = ""
        let bodyStyle = ""
        #endif
        let policy = policy(allowRemote: allowRemote)
        let shown = turned ? DarkColors.adapt(html) : DarkColors.withoutDarkSchemeRules(html)
        return """
            <!DOCTYPE html><html\(rootStyle)><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="\(policy)">
            <meta http-equiv="x-dns-prefetch-control" content="off">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="color-scheme" content="\(scheme)">
            <style>
            body { font: -apple-system-body; margin: 0; padding: 0 16px 16px; word-wrap: break-word; }
            img { max-width: 100%; height: auto; }
            table { max-width: 100% !important; }
            \(background)
            </style></head><body\(bodyStyle)>
            \(withoutAutofocus(withoutDirectives(shown)))
            </body></html>
            """
    }

    /// The page's Content Security Policy: no script, frame, form, font or fetch, and pictures only
    /// attached or written in, or from the web once the owner allowed them. The compose editor's page
    /// has the same.
    static func policy(allowRemote: Bool) -> String {
        let images = allowRemote ? "cid: data: http: https:" : "cid: data:"
        return "default-src 'none'; script-src 'none'; object-src 'none'; frame-src 'none'; "
            + "img-src \(images); style-src 'unsafe-inline'; font-src 'none'; connect-src 'none'; "
            + "media-src 'none'; form-action 'none'; base-uri 'none'"
    }

    /// The message's HTML with every `<link` and `<meta` opening (and `</link`, `</meta`) renamed
    /// `<x-link`, `<x-meta`: unknown elements, which fetch nothing and show nothing, wherever they
    /// stand (in an attribute or a broken tag too), so neither can preconnect, prefetch or refresh
    /// before the owner allows anything. The page sets its own charset and viewport. Case does not
    /// matter; one linear pass.
    static func withoutDirectives(_ html: String) -> String {
        let scalars = Array(html.unicodeScalars)
        var out = String.UnicodeScalarView()
        out.reserveCapacity(scalars.count)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "<", opensDirective(scalars, at: index) {
                let closing = index + 1 < scalars.count && scalars[index + 1] == "/"
                out.append(contentsOf: (closing ? "</x-" : "<x-").unicodeScalars)
                index += closing ? 2 : 1
            } else {
                out.append(scalar)
                index += 1
            }
        }
        return String(out)
    }

    /// Takes `autofocus` off whatever in the laid-out page still carries it (markup the rewrite read
    /// otherwise than WebKit, an open shadow root) and makes each such element `inert`, which WebKit
    /// never focuses, so the one it queued to focus is passed over when the view takes the focus. SVG
    /// and MathML ignore `inert`: their outermost root is wrapped in an inert span instead, which holds
    /// off the whole of that SVG or MathML, its links too. The page and its body are never made inert,
    /// which would leave the whole message dead, and are no stop for the focus. No element keeps a
    /// `contenteditable`, and the page and its body are read-only by an important style written on
    /// them, which outranks the message's own CSS; CSS that makes one element inside editable is left
    /// (writing that style on every element would cost every newsletter a restyle), so typing could
    /// change only what is shown, never the message. A form field stays typable. Then whatever has the
    /// focus anyway is blurred, also if the walk failed. A closed shadow root is out of any script's
    /// reach; the rewrite renames what is in it. Nothing is moved but an SVG or MathML root into its
    /// wrapper, so the page stays as laid out (shadow roots too); an element a message built to take
    /// the focus can no longer be clicked into, which a message read here does not need. Linear: every
    /// element is looked at once. Run once the page is laid out, before it is shown. The DOM's own
    /// functions are called, so a message's element named like one cannot stand in for it. The app's
    /// own script.
    /// Asks again for the page's `cid:` pictures (they came after it), and returns once each has
    /// loaded or failed, or after three seconds. The DOM's own functions are called, so a message's
    /// element named like one cannot stand in for it. The app's own script.
    static let cidRefetchScript = """
        const all = Document.prototype.querySelectorAll;
        const getAttribute = Element.prototype.getAttribute;
        const setAttribute = Element.prototype.setAttribute;
        const removeAttribute = Element.prototype.removeAttribute;
        const listen = EventTarget.prototype.addEventListener;
        const waits = [];
        for (const image of all.call(document, "img")) {
          const source = getAttribute.call(image, "src");
          if (source === null || !/^\\s*cid:/i.test(source)) continue;
          waits.push(new Promise((done) => {
            listen.call(image, "load", done, { once: true });
            listen.call(image, "error", done, { once: true });
          }));
          removeAttribute.call(image, "src");
          setAttribute.call(image, "src", source);
        }
        await Promise.race([Promise.all(waits), new Promise((done) => setTimeout(done, 3000))]);
        return waits.length;
        """

    static let unfocusScript = """
        (() => {
          const all = Document.prototype.querySelectorAll;
          const inRoot = DocumentFragment.prototype.querySelectorAll;
          const shadowRoot = Object.getOwnPropertyDescriptor(Element.prototype, "shadowRoot").get;
          const hasAttribute = Element.prototype.hasAttribute;
          const setAttribute = Element.prototype.setAttribute;
          const removeAttribute = Element.prototype.removeAttribute;
          const getter = (name) => Object.getOwnPropertyDescriptor(Document.prototype, name).get;
          const root = getter("documentElement").call(document);
          const body = getter("body").call(document);
          const parent = Object.getOwnPropertyDescriptor(Node.prototype, "parentNode").get;
          let taken = 0;
          // SVG and MathML ignore `inert`: their outermost root is wrapped, once, in an inert span
          // that draws nothing of its own.
          const foreign = new Set();
          const walk = (tree, query) => {
            for (const element of query.call(tree, "*")) {
              // A message is read here, not written.
              removeAttribute.call(element, "contenteditable");
              if (hasAttribute.call(element, "autofocus")) {
                removeAttribute.call(element, "autofocus");
                taken += 1;
                if (element === root || element === body) {
                  // The page and its body are not made inert, which would leave the whole message
                  // dead; they are no stop for the focus (above) and not to be typed into.
                } else if (element instanceof HTMLElement) {
                  setAttribute.call(element, "inert", "");
                } else {
                  let top = element;
                  for (let up = parent.call(top); up instanceof Element && !(up instanceof HTMLElement);
                    up = parent.call(top)) top = up;
                  foreign.add(top);
                }
              }
              const inner = shadowRoot.call(element);
              if (inner) walk(inner, inRoot);
            }
          };
          try {
            // A message's own `<body>` tag lends ours its attributes: the page is read here, not
            // written, and takes no focus of its own.
            for (const element of [root, body]) {
              if (!(element instanceof HTMLElement)) continue;
              removeAttribute.call(element, "tabindex");
              // Nor by its CSS: written on the page and its body and marked important, which outranks
              // the message's own. (Not on every element, which would cost every newsletter a restyle.)
              try {
                const styleOf = Object.getOwnPropertyDescriptor(HTMLElement.prototype, "style").get;
                CSSStyleDeclaration.prototype.setProperty.call(
                  styleOf.call(element), "-webkit-user-modify", "read-only", "important");
              } catch (error) {}
            }
            walk(document, all);
            for (const top of foreign) {
              const wrapper = Document.prototype.createElement.call(document, "span");
              setAttribute.call(wrapper, "inert", "");
              setAttribute.call(wrapper, "style", "display: contents !important");
              Element.prototype.replaceWith.call(top, wrapper);
              Node.prototype.appendChild.call(wrapper, top);
            }
          } finally {
            // Last, whatever has the focus anyway gives it up, with the blur of its own kind.
            const active = getter("activeElement").call(document);
            if (active && active !== body) {
              const kind = active instanceof SVGElement ? SVGElement
                : typeof MathMLElement === "function" && active instanceof MathMLElement ? MathMLElement
                : HTMLElement;
              try { kind.prototype.blur.call(active); } catch (error) {}
            }
          }
          return taken;
        })()
        """

    /// The message's HTML with every `autofocus` and `contenteditable` attribute renamed (`x-autofocus`,
    /// `x-contenteditable`), which does nothing: a message never takes the focus by itself (the phone's
    /// keyboard, the Mac's scrolling keys) and is read, not written.
    /// Tags are read as a browser reads them (attribute names, values quoted or not, comments, and the
    /// elements whose content is text); only attribute names change. One linear pass.
    static func withoutAutofocus(_ html: String) -> String {
        var renamer = AttributeRenamer(html: Array(html.unicodeScalars), names: ["autofocus", "contenteditable"])
        return renamer.run()
    }

    /// Whether `link` or `meta` (after an optional `/`) follows the `<` at `start`, as a whole name.
    private static func opensDirective(_ scalars: [Unicode.Scalar], at start: Int) -> Bool {
        var index = start + 1
        if index < scalars.count, scalars[index] == "/" {
            index += 1
        }
        for name in ["link", "meta"] {
            let letters = Array(name.unicodeScalars)
            guard index + letters.count <= scalars.count else { continue }
            let matches = letters.indices.allSatisfy { offset in
                String(scalars[index + offset]).lowercased() == String(letters[offset])
            }
            guard matches else { continue }
            let after = index + letters.count
            guard after < scalars.count else { return true }
            let next = scalars[after]
            if next == ">" || next == "/" || next.properties.isWhitespace {
                return true
            }
        }
        return false
    }
}

/// Which links may be opened at all (after the owner has seen the real address).
public enum LinkPolicy {
    public static let schemes: Set<String> = ["http", "https", "mailto", "tel"]

    public static func isOpenable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return schemes.contains(scheme)
    }
}

/// Serves `cid:` addresses from the pictures of the message's own the engine gave. The pictures
/// can come after the page (`update`): the web view keeps its handler, and asks again.
@MainActor
public final class CIDSchemeHandler: NSObject, WKURLSchemeHandler {
    private var byID: [String: CIDPicture]
    /// The pictures it serves, by their normalised Content-ID.
    var pictures: [String: CIDPicture] { byID }

    /// `pictures` by their normalised Content-ID (`normalize`).
    public init(pictures: [String: CIDPicture]) {
        byID = pictures
    }

    /// Serves `pictures` from now on; true when that is a picture it did not serve before.
    func update(_ pictures: [String: CIDPicture]) -> Bool {
        let gained = pictures.keys.contains { byID[$0] == nil }
        byID = pictures
        return gained
    }

    /// `<a@b>`, `a@b` and a percent-escaped `cid:` address all name the same part.
    nonisolated static func normalize(_ contentID: String) -> String {
        var text = contentID.trimmingCharacters(in: .whitespaces)
        if text.lowercased().hasPrefix("cid:") { text = String(text.dropFirst(4)) }
        text = text.removingPercentEncoding ?? text
        if text.hasPrefix("<") { text = String(text.dropFirst()) }
        if text.hasSuffix(">") { text = String(text.dropLast()) }
        return text.lowercased()
    }

    func picture(for url: URL?) -> CIDPicture? {
        guard let url, url.scheme?.lowercased() == "cid" else { return nil }
        return byID[Self.normalize(url.absoluteString)]
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, let found = picture(for: url) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let response = URLResponse(
            url: url, mimeType: found.type, expectedContentLength: found.data.count, textEncodingName: nil)
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(found.data)
        urlSchemeTask.didFinish()
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}
