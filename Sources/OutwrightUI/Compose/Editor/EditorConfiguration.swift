// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import WebKit

/// The compose editor's web view is locked as Reading's is (`ReadingConfiguration`): the page's own
/// JavaScript off, no cookies, the one shared store kept only in memory, Reading's rule list
/// blocking every load but pictures. Our editing script runs in a content world of its own, which
/// the page's content can neither see nor reach.
@MainActor
enum EditorConfiguration {
    /// The world our editing script and its bridge live in.
    static let world = WKContentWorld.world(name: "outwright-editor")
    /// The name the script posts to the app under, in `world` only.
    nonisolated static let bridgeName = "editor"

    /// `source` as a script of ours, run in `world` in the main frame once the document has loaded.
    static func userScript(_ source: String) -> WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world)
    }

    /// Reading's locked configuration with our `script` in it, and `bridge`, when given, answering the
    /// script's messages in `world`. The rule list is put on by `load`, once it is compiled.
    static func make(
        allowRemote: Bool, cidHandler: any WKURLSchemeHandler, script: WKUserScript,
        bridge: (any WKScriptMessageHandlerWithReply)? = nil
    ) -> WKWebViewConfiguration {
        let configuration = ReadingConfiguration.make(allowRemote: allowRemote, cidHandler: cidHandler)
        equip(configuration.userContentController, script: script, bridge: bridge)
        return configuration
    }

    /// Puts our `script`, and `bridge` when given, on `content`: a new configuration's, or that of a
    /// view made ahead (`SpareWebViews`) before its page loads.
    static func equip(
        _ content: WKUserContentController, script: WKUserScript, bridge: (any WKScriptMessageHandlerWithReply)?
    ) {
        content.addUserScript(script)
        if let bridge {
            content.addScriptMessageHandler(bridge, contentWorld: world, name: bridgeName)
        }
    }

    /// Loads `page` into `webView` once Reading's rule list is on it and the shared store refuses
    /// cookies. Fails closed: without the rule list nothing is loaded and `onUnavailable` runs.
    static func load(
        _ webView: WKWebView, page: String, allowRemote: Bool, onUnavailable: @escaping @MainActor () -> Void
    ) {
        ReadingRuleLists.list(allowRemote: allowRemote) { list in
            guard let list else {
                onUnavailable()
                return
            }
            ReadingConfiguration.whenCookiesRefused {
                ReadingConfiguration.use(list, on: webView)
                webView.loadHTMLString(page, baseURL: nil)
            }
        }
    }
}
