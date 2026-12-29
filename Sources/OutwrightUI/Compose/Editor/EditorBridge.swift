// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// What the formatting bar asks of the editor, applied to the selection.
enum EditorCommand: Sendable, Hashable {
    case bold, italic, underline, strikethrough, bulletList, numberedList, indent, outdent
    /// Takes the selection's character formatting off (bold to colour); paragraphs keep theirs.
    case clearFormatting
    case style(TextStyle)
    /// nil: Default, the font taken off.
    case font(EditorFont?)
    case size(TextSize)
    /// nil: Automatic, the colour taken off.
    case colour(TextColour?)
    case align(EditorAlignment)
    /// Links the selection to the address, or takes the link off it with nil; with no selection the
    /// link goes in at the caret, showing `text` (the address when nil).
    case link(URL?, text: String? = nil)
}

extension EditorCommand {
    /// The commands that take no value, by the name the editing script knows them by.
    private static let plain: [EditorCommand: String] = [
        .bold: "bold", .italic: "italic", .underline: "underline", .strikethrough: "strikethrough",
        .bulletList: "bulletList", .numberedList: "numberedList", .indent: "indent", .outdent: "outdent",
        .clearFormatting: "clearFormatting"
    ]

    /// The script's name and value for every command but a link (which the controller checks first).
    var wire: (name: String, value: String)? {
        if let name = Self.plain[self] { return (name, "") }
        switch self {
        case .style(let style): return ("style", style.block)
        case .font(let font): return ("font", font?.stack ?? "")
        case .size(let size): return ("size", size.step)
        case .colour(let colour): return ("colour", colour?.hex ?? "")
        case .align(let alignment): return ("align", alignment.wire)
        default: return nil
        }
    }
}

/// What the selection is, so the formatting bar shows it.
struct EditorSelection: Equatable, Sendable {
    var bold = false
    var italic = false
    var underline = false
    var list: ListKind?
    var link: URL?
    /// Text is selected, not just a caret: a link goes on it.
    var hasRange = false
    var strikethrough = false
    /// nil: the selection spans paragraphs of different styles, or a block that is none of them.
    var style: TextStyle? = .normal
    /// nil: Default.
    var font: EditorFont?
    var size: TextSize = .normal
    /// nil: Automatic.
    var colour: TextColour?
    var alignment: EditorAlignment = .left
    /// In an indent or a nested list: outdent applies.
    var indented = false

    enum ListKind: Sendable, Equatable {
        case bullet, numbered
    }
}

/// The owner's part as it is now.
struct EditorChange: Equatable, Sendable {
    var html: String
    /// The body holds text other than white space, or a picture.
    var hasContent: Bool
    /// The owner changed the body since the page was loaded: a body read but never changed is not
    /// taken in place of the one it started as.
    var edited = true
}

/// The editor as the compose model drives it.
@MainActor protocol ComposeEditing: AnyObject {
    func apply(_ command: EditorCommand)
    /// Puts `<img src="cid:…">` where the caret is (or was, before the focus went).
    func insertPicture(contentID: String)
    /// Puts `html` in the signature's place (the first `div#Signature` outside a quote) in place of
    /// what it holds. Where the body has none, it is added at the end when `addingWhenMissing` (the
    /// message started without one), else nothing is done (the owner removed it).
    func replaceSignature(html: String, addingWhenMissing: Bool)
    /// The body read now; nil when the page is gone.
    func currentContent() async -> EditorChange?
    func focus()
}

/// What the editor tells the compose model.
@MainActor protocol ComposeEditorEvents: AnyObject {
    /// The body changed: once the owner pauses for 300 ms, and at most every 2 s while they type on.
    func editorChanged(_ change: EditorChange)
    /// The owner changed the body: told at once, before the change is reported.
    func editorEdited()
    func editorSelected(_ selection: EditorSelection)
    /// Pictures were pasted or dropped, and `failed` those the editor could not take: for each
    /// picture its content id, which the editor shows it by, or nil when it was not added.
    func editorPasted(
        _ pictures: [EditorMessage.PastedPicture], failed: ComposeModel.AttachFailures
    ) async -> [String?]
    /// Files that are no pictures were dropped in the text, and `failed` those the editor could not take.
    func editorDropped(_ files: [EditorMessage.DroppedFile], failed: ComposeModel.AttachFailures) async
    /// Pictures from the web were pasted where such pictures are allowed: for each its content id
    /// once fetched, or nil when it could not be had (nil: its address couldn't be read).
    func editorFetched(_ urls: [URL?]) async -> [String?]
    /// The owner started or stopped writing in the body.
    func editorFocused(_ focused: Bool)
    /// The editor is going (its view is taken down): `lastRead` is the page read once more as it
    /// went, so what was typed since its last report is still had.
    func editorGoing(_ lastRead: Task<EditorChange?, Never>)
}

extension ComposeEditorEvents {
    func editorFocused(_ focused: Bool) {}
}

/// The script's messages, read from what it posts. Our own script posts them, in a world the page
/// can't reach; they are still read field by field, never trusted to be whole.
enum EditorMessage: Equatable {
    case changed(EditorChange)
    case edited
    case selected(EditorSelection)
    /// Pictures pasted or dropped, and those the script could not take.
    case pasted([PastedPicture], failed: ComposeModel.AttachFailures)
    /// Files dropped that are no pictures, and those the script could not take.
    case dropped([DroppedFile], failed: ComposeModel.AttachFailures)
    /// Pictures from the web pasted, to be fetched: nil for an address that can't be read, so each
    /// answer keeps its picture's place.
    case remote([URL?])
    case focused(Bool)

    /// A picture pasted, with its type as the pasteboard named it.
    struct PastedPicture: Equatable, Sendable {
        var type: String
        var data: Data
    }

    /// A file dropped, with its name and type as the drop named them.
    struct DroppedFile: Equatable, Sendable {
        var name: String
        var type: String
        var data: Data
    }

    /// The most pictures or files one paste or drop takes, and the largest each may be.
    static let picturesPerPaste = 20
    static let pictureBytes = 25 << 20

    init?(_ body: Any) {
        guard let fields = body as? [String: Any], let kind = fields["kind"] as? String else { return nil }
        switch kind {
        case "change":
            guard let html = fields["html"] as? String else { return nil }
            self = .changed(EditorChange(
                html: html, hasContent: fields["hasContent"] as? Bool ?? true,
                edited: fields["edited"] as? Bool ?? true))
        case "selection":
            self = .selected(Self.selection(fields))
        case "edited":
            self = .edited
        case "focus":
            self = .focused(fields["focused"] as? Bool ?? false)
        case "pasted", "files", "remote":
            self = Self.transfer(kind, fields)
        default:
            return nil
        }
    }

    private static func selection(_ fields: [String: Any]) -> EditorSelection {
        var selection = EditorSelection()
        selection.bold = fields["bold"] as? Bool ?? false
        selection.italic = fields["italic"] as? Bool ?? false
        selection.underline = fields["underline"] as? Bool ?? false
        switch fields["list"] as? String {
        case "bullet": selection.list = .bullet
        case "numbered": selection.list = .numbered
        default: selection.list = nil
        }
        selection.link = (fields["link"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        selection.hasRange = fields["range"] as? Bool ?? false
        selection.strikethrough = fields["strike"] as? Bool ?? false
        if let block = fields["block"] {
            selection.style = (block as? String).flatMap(TextStyle.init(block:))
        }
        selection.font = (fields["font"] as? String).flatMap(EditorFont.init(declared:))
        selection.size = (fields["size"] as? String).map(TextSize.init(declared:)) ?? .normal
        selection.colour = (fields["colour"] as? String).flatMap(TextColour.init(declared:))
        selection.alignment = (fields["align"] as? String).map(EditorAlignment.init(declared:)) ?? .left
        selection.indented = fields["indented"] as? Bool ?? false
        return selection
    }

    /// A paste, a drop or pictures from the web to fetch, read.
    private static func transfer(_ kind: String, _ fields: [String: Any]) -> EditorMessage {
        var failed = failures(fields)
        switch kind {
        case "pasted":
            // Each picture keeps its place, so the ids answered match them: one that can't be read
            // goes on empty, and the model counts it.
            let pictures = files(fields["pictures"], failed: &failed).map { file in
                let type = file?.type ?? ""
                let shown = type.lowercased().hasPrefix("image/") ? type : "image/png"
                return PastedPicture(type: shown, data: file?.data ?? Data())
            }
            return .pasted(pictures, failed: failed)
        case "files":
            let listed = files(fields["files"], failed: &failed)
            failed.unreadable += listed.filter { $0 == nil }.count
            return .dropped(listed.compactMap { $0 }, failed: failed)
        default:
            let urls = (fields["urls"] as? [Any] ?? []).prefix(picturesPerPaste)
            return .remote(urls.map { ($0 as? String).flatMap(URL.init(string:)) })
        }
    }

    /// What the script counted as not taken: too large, or past the most one paste takes.
    private static func failures(_ fields: [String: Any]) -> ComposeModel.AttachFailures {
        let count = { (key: String) in min(max(fields[key] as? Int ?? 0, 0), 10_000) }
        return ComposeModel.AttachFailures(tooLarge: count("tooLarge"), pastTheLimit: count("pastTheLimit"))
    }

    /// The files listed, at most `picturesPerPaste` (the rest counted in `failed`); nil for one that
    /// can't be read.
    private static func files(_ listed: Any?, failed: inout ComposeModel.AttachFailures) -> [DroppedFile?] {
        let items = listed as? [Any] ?? []
        failed.pastTheLimit += max(items.count - Self.picturesPerPaste, 0)
        return items.prefix(Self.picturesPerPaste).map { item -> DroppedFile? in
            guard let file = item as? [String: Any], let encoded = file["data"] as? String,
                encoded.utf8.count <= Self.pictureBytes / 3 * 4 + 4, let data = Data(base64Encoded: encoded),
                !data.isEmpty
            else { return nil }
            let type = (file["type"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "application/octet-stream"
            let name = (file["name"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(255)) } ?? "File"
            return DroppedFile(name: name, type: type, data: data)
        }
    }
}
