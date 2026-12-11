// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

@testable import OutwrightUI

/// The compose editor as the model drives it, recorded: what it was asked, and the body it holds
/// now (`content`), which it reads back when asked.
@MainActor final class FakeComposeEditor: ComposeEditing {
    private(set) var applied: [EditorCommand] = []
    private(set) var pictures: [String] = []
    private(set) var signatures: [String] = []
    /// For each signature, whether it was to be added where the body has none.
    private(set) var added: [Bool] = []
    private(set) var focused = 0
    /// What `currentContent()` answers; nil: the page is gone.
    var content: EditorChange?

    func apply(_ command: EditorCommand) { applied.append(command) }
    func insertPicture(contentID: String) { pictures.append(contentID) }
    func replaceSignature(html: String, addingWhenMissing: Bool) {
        signatures.append(html)
        added.append(addingWhenMissing)
    }
    func currentContent() async -> EditorChange? { content }
    func focus() { focused += 1 }
}

extension ComposeModel {
    /// The owner wrote `html` in the editor, which reported it.
    func typed(_ html: String) {
        editorChanged(EditorChange(html: html, hasContent: true))
    }
}
