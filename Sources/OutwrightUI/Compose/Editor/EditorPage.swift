// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The compose editor's page: a shell of our own around the owner's part, which is written in. The
/// content is as hostile as a message being read (a forward, another client's draft, a paste), so
/// the page carries Reading's Content Security Policy (no script, frame, form or fetch; pictures only
/// attached, written in, or from the web when allowed), and the content's `<link>` and `<meta>`
/// (a refresh, a prefetch) are renamed into elements that do nothing, as Reading renames them.
enum EditorPage {
    static func html(content: String, allowRemote: Bool) -> String {
        let policy = ReadingConfiguration.policy(allowRemote: allowRemote)
        // `contenteditable` and `autofocus` in the content are renamed: no part of it is closed to
        // the owner's editing, and none takes the focus by itself. The body is editable by an
        // important style written on it too, which outranks any rule of the content's own.
        let body = ReadingConfiguration.withoutAutofocus(ReadingConfiguration.withoutDirectives(content))
        return """
            <!DOCTYPE html><html><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="\(policy)">
            <meta http-equiv="x-dns-prefetch-control" content="off">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="color-scheme" content="light">
            <style>
            html { background: #fff; color: #000; }
            body { font: -apple-system-body; font-size: medium; margin: 0; padding: 8px 16px 16px; min-height: 80vh; \
            word-wrap: break-word; outline: none; }
            img { max-width: 100%; height: auto; }
            table { max-width: 100% !important; }
            \(darkLayer)
            </style></head>\
            <body contenteditable="true" style="-webkit-user-modify: read-write !important">\(body)</body></html>
            """
    }

    /// The page's zoom that shows Normal text (CSS `medium`, 16px, the size a recipient's client
    /// gives unset text, so a size taken off writes nothing) at the system's body size `bodySize`:
    /// on the phone, the owner's text size (Dynamic Type). 1 for a size that is no size.
    static func zoom(bodySize: CGFloat) -> CGFloat {
        guard bodySize.isFinite, bodySize > 0 else { return 1 }
        return bodySize / 16
    }

    /// Dark mode shows the content dark while it is written, without touching the document: the
    /// page is inverted and its pictures inverted back, only while the system is dark. The HTML read
    /// back is the light one.
    static let darkLayer = """
        @media (prefers-color-scheme: dark) { html { filter: invert(1) hue-rotate(180deg) } \
        img, picture, video { filter: invert(1) hue-rotate(180deg) } }
        """
}
