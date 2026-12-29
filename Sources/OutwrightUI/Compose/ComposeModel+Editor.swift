// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import ImageIO
import OutwrightClient
import UniformTypeIdentifiers

/// The owner's part as the editor holds it: HTML, reported by the editor as it changes and read
/// once more before the message is kept or sent, so the last characters typed go with it.
extension ComposeModel: ComposeEditorEvents {
    func editorChanged(_ change: EditorChange) {
        take(change)
    }

    func editorEdited() {
        guard !isFinished, !bodyChanged else { return }
        bodyChanged = true
    }

    func editorSelected(_ selection: EditorSelection) {
        self.selection = selection
    }

    func editorFocused(_ focused: Bool) {
        isWriting = focused
    }

    func editorGoing(_ lastRead: Task<EditorChange?, Never>) {
        partingRead = lastRead
    }

    /// The editor the screen made, which the body is written in from now on.
    func attachEditor(_ editor: any ComposeEditing) {
        self.editor = editor
        if focusOnAttach {
            focusOnAttach = false
            editor.focus()
        }
    }

    /// The owner writes in the body: the editor takes the focus, once it is there.
    func focusBody() {
        if let editor { editor.focus() } else { focusOnAttach = true }
    }

    /// A button of the formatting bar: applied to the selection in the editor.
    func format(_ command: EditorCommand) {
        editor?.apply(command)
    }

    /// Asks for a link to put on the selection, or in at the caret.
    func askForLink() {
        linkAsked = true
    }

    /// The selection's size a step bigger or smaller (the Mac's Bigger and Smaller); nothing past the
    /// largest or the smallest.
    func stepSize(bigger: Bool) {
        guard let size = bigger ? selection.size.bigger : selection.size.smaller else { return }
        format(.size(size))
    }

    /// The bar's link, as typed: on the selection, or in at the caret showing `text` (the address
    /// when empty). False when it is neither a web nor a mail address.
    func addLink(_ typed: String, text: String) -> Bool {
        guard let url = ComposeToolbar.linkURL(typed) else { return false }
        let shown = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let written = shown.isEmpty ? typed.trimmingCharacters(in: .whitespaces) : shown
        format(.link(url, text: selection.hasRange ? nil : written))
        return true
    }

    /// The body as the message starts, from `startHTML`; `text` is the start's text.
    func startBody(text: String) {
        bodyHTML = startHTML
        keptBody = startHTML
        editorHTML = startHTML
        namedIDs = Self.contentIDs(in: startHTML)
        seenIDs = namedIDs
        hadSignature = startHTML.contains(#"<div id="Signature">"#)
        hasContent = Self.holdsContent(text: text, html: startHTML)
    }

    /// The body as the editor reports it. What the screen draws of it is set only when it changes,
    /// so a report while the owner types redraws nothing.
    func take(_ change: EditorChange) {
        guard !isFinished else { return }
        bodyHTML = change.html
        editorHTML = change.html
        edited = true
        if hasContent != change.hasContent { hasContent = change.hasContent }
        let changed = change.html != keptBody
        if bodyChanged != changed { bodyChanged = changed }
        namedIDs = Self.contentIDs(in: change.html)
        if !namedIDs.isSubset(of: seenIDs) { seenIDs.formUnion(namedIDs) }
    }

    /// Reads the editor now: what was typed since its last report is taken; once the editor has
    /// gone, its last reading as it went.
    func readEditor() async {
        let now: EditorChange?
        if let editor {
            now = await editor.currentContent()
        } else if let partingRead {
            now = await partingRead.value
        } else {
            return
        }
        guard let now, now.edited else { return }
        take(now)
    }

    /// The owner's part as it goes to the engine: as it started while nothing was edited (the text
    /// alone when it had no HTML), else the editor's HTML.
    var outgoingBody: (text: String, html: String?) {
        if !edited, let startText { return (startText, nil) }
        return ("", edited ? bodyHTML : startHTML)
    }

    /// The files that go: every file, and of the pictures the text has shown those it still names.
    /// A file whose content id the text never named (a draft another client kept) goes too.
    var outgoingFiles: [OutgoingFile] {
        attachments.filter(goes).map { file in
            OutgoingFile(name: file.name, type: file.type, data: file.data, contentID: file.contentID)
        }
    }

    /// Whether a file goes with the message: not a picture the text showed and no longer does. Such
    /// a picture is kept (an undo brings it back) but goes only once the text shows it again.
    func goes(_ file: MailAttachmentData) -> Bool {
        guard edited, let id = file.contentID.map(CIDSchemeHandler.normalize) else { return true }
        return !seenIDs.contains(id) || namedIDs.contains(id)
    }

    /// The attachments shown as chips, by their place in `attachments`: the files the text doesn't
    /// show, as Outlook lists them; a picture in the text is not one.
    var chips: [Int] {
        attachments.indices.filter { index in
            guard let id = attachments[index].contentID else { return true }
            return !seenIDs.contains(CIDSchemeHandler.normalize(id))
        }
    }

    /// The pictures the editor shows by `cid:`, by their normalised content id.
    var inlinePictures: [String: CIDPicture] {
        var pictures: [String: CIDPicture] = [:]
        for file in attachments {
            guard let id = file.contentID else { continue }
            pictures[CIDSchemeHandler.normalize(id)] = CIDPicture(type: file.type, data: file.data)
        }
        return pictures
    }

    /// Adds a picture to the text: a file with a content id of its own; nil when it doesn't fit.
    func attachInline(_ picture: MailAttachmentData) -> String? {
        var file = picture
        let id = UUID().uuidString.lowercased() + "@outwright.invalid"
        file.contentID = id
        guard attach(file) else { return nil }
        seenIDs.insert(CIDSchemeHandler.normalize(id))
        return id
    }

    /// A picture added from Photos, the camera or a file goes in the text at the caret when the
    /// editor is there, else it is attached; false when it doesn't fit.
    func addPicture(_ picture: MailAttachmentData) -> Bool {
        guard let editor, Self.showsInline(picture.type) else { return attach(picture) }
        guard let id = attachInline(picture) else { return false }
        editor.insertPicture(contentID: id)
        return true
    }

    /// The kinds of picture every reader shows in the text.
    nonisolated static func showsInline(_ type: String) -> Bool {
        ["image/jpeg", "image/png", "image/gif", "image/webp"].contains(type.lowercased())
    }

    /// A picture as it goes in the text, read from its bytes: as it is when every reader shows its
    /// kind, as JPEG when it is HEIC, HEIF, TIFF or BMP; nil when it is no such picture. It decodes,
    /// so it runs away from the main actor.
    nonisolated static func inlinePicture(_ data: Data) -> InlinePicture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let identifier = CGImageSourceGetType(source) as String?, let kind = UTType(identifier)
        else { return nil }
        if let type = kind.preferredMIMEType, showsInline(type) {
            let suffix = kind.conforms(to: .jpeg) ? "jpg" : kind.preferredFilenameExtension ?? "png"
            return InlinePicture(type: type, suffix: suffix, data: data)
        }
        guard [UTType.heic, .heif, .tiff, .bmp].contains(where: kind.conforms(to:)), let jpeg = jpeg(from: data)
        else { return nil }
        return InlinePicture(type: "image/jpeg", suffix: "jpg", data: jpeg)
    }

    /// A picture as it goes in the text: its type, the suffix its name takes, and its bytes.
    struct InlinePicture: Sendable {
        var type: String
        var suffix: String
        var data: Data
    }

    /// The content ids the HTML names in `cid:` addresses, their character references read, normalised.
    static func contentIDs(in html: String) -> Set<String> {
        var ids = Set<String>()
        var rest = html[...]
        while let found = rest.range(of: "cid:", options: .caseInsensitive) {
            let tail = rest[found.upperBound...]
            let end = tail.firstIndex { "\"' >)".contains($0) || $0.isWhitespace } ?? tail.endIndex
            ids.insert(CIDSchemeHandler.normalize(HTMLReferences.decoded(String(tail[..<end]))))
            rest = tail[end...]
        }
        return ids
    }

    /// The text made into lines of HTML, for an editor holding a start that has no HTML.
    static func html(fromText text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.isEmpty ? "<div><br></div>" : "<div>" + escaped(String(line)) + "</div>" }
            .joined()
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Whether a start holds anything: text other than white space, or a picture.
    static func holdsContent(text: String, html: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || html.range(of: "<img", options: .caseInsensitive) != nil
    }
}
