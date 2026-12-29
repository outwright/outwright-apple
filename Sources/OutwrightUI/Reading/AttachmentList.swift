// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

/// A message's attachments, as the engine listed them; tapping one fetches it from the engine and
/// opens it (`opensAttachment`).
struct AttachmentList: View {
    @ScaledMetric(relativeTo: .title2) private var iconWidth: CGFloat = 36
    @Environment(AppModel.self) private var app: AppModel?
    /// The engine's id of the message.
    let message: String
    let attachments: [MailPart]
    /// What the modules add to each attachment's menu.
    var actions: [any AttachmentAction] = []
    var account: EngineAccount?
    @State private var opening: ShownAttachment?
    /// The bytes of the small attachments a module's menu is offered for, by index.
    @State private var loaded: [Int: MailAttachmentData] = [:]
    /// The attachments being fetched to open, and whether the last couldn't be had.
    @State private var fetching = AttachmentFetching()

    /// The largest attachment whose bytes are fetched up front, for the modules' menus: one that
    /// comes in a single answer.
    static let menuBytes = 512 << 10
    /// The view of the module action chosen, shown in a sheet.
    @State private var actionView: ActionSheet?

    private struct ActionSheet: Identifiable {
        let id = UUID()
        let view: AnyView
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if fetching.unavailable {
                Text(ui: "This attachment couldn't be loaded. Try again.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
            }
            ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
                Button {
                    open(attachment)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: AttachmentFiles.icon(attachment.type))
                            .font(.title2)
                            .foregroundStyle(Theme.accent)
                            .frame(width: iconWidth)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(attachment.shownName.isEmpty ? String(localized: "Attachment", bundle: .module)
                                : attachment.shownName)
                                .lineLimit(1)
                            Text(
                                ByteCountFormatter.string(
                                    fromByteCount: Int64(attachment.size), countStyle: .file))
                                .font(.footnote)
                                .foregroundStyle(Theme.secondaryText)
                        }
                        Spacer()
                        // Fetched from the engine to open: shown when it takes a moment.
                        WaitIndicator(fetching.isFetching(attachment.index))
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.separator))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(ActionMenu(items: items(for: attachment)) { actionView = ActionSheet(view: $0) })
                .modifier(AttachmentDragOut(app: app, message: message, part: attachment) { open(attachment) })
            }
        }
        .opensAttachment($opening, unavailable: $fetching.unavailable)
        .closesForQuit($actionView)
        .sheet(item: $actionView) { $0.view.sheetSize(.card) }
        .task(id: message) { await loadForMenus() }
    }

    private func open(_ part: MailPart) {
        let source = AttachmentSource(message: message, index: part.index)
        // An attached message is read by the engine as a message: its bytes are not fetched here.
        if AttachmentFiles.isMessage(name: part.name, type: part.type) {
            fetching.unavailable = false
            opening = ShownAttachment(message: source, name: part.shownName, type: part.type)
            return
        }
        if let data = loaded[part.index] {
            opening = ShownAttachment(file: data, from: source)
            return
        }
        Task {
            guard let data = await fetching.fetch(part.index, of: message, from: app) else { return }
            opening = ShownAttachment(file: data, from: source)
        }
    }

    /// The small attachments' bytes, so a module's menu (a key or a certificate to add) is there
    /// on a long press; none fetched when no module has actions.
    private func loadForMenus() async {
        guard !actions.isEmpty, let app else { return }
        for part in attachments where part.size <= Self.menuBytes && loaded[part.index] == nil {
            if let data = await app.attachment(message, index: part.index) { loaded[part.index] = data }
        }
    }
}

/// The attachment's long-press menu of module actions; none when no module has one for it.
private struct ActionMenu: ViewModifier {
    let items: [AttachmentActionItem]
    let show: (AnyView) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if items.isEmpty {
            content
        } else {
            content.contextMenu {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Button {
                        show(item.perform())
                    } label: {
                        Label { item.title } icon: { Image(systemName: item.systemImage) }
                    }
                }
            }
        }
    }
}

extension AttachmentList {
    fileprivate func items(for part: MailPart) -> [AttachmentActionItem] {
        guard let data = loaded[part.index] else { return [] }
        return actions.compactMap { $0.action(for: part, data: data, account: account) }
    }
}

/// Attachments are written to a private temporary folder for Quick Look: the one shown, until it is
/// closed or another is opened.
enum AttachmentFiles {
    /// How an attachment is opened.
    enum Presentation: Equatable {
        /// Quick Look: pictures, PDFs, documents.
        case quickLook
        /// HTML, in the locked web view like a message (Quick Look would render it in a web view of
        /// its own, outside the lock).
        case lockedWeb
        /// Markup that can carry script or fetches (SVG, XML): its text only, or shared.
        case text
        /// A file of no kind shown here, or not what the message says it is: offered to another app.
        case opaque
        /// A message attached to another (a forwarded .eml): read by the engine and shown as a message.
        case message
    }

    /// Whether an attachment of this name and type is a message, as the engine reads one
    /// (`mail.attached`): by its type, or a .eml name under a type that says nothing of the bytes.
    static func isMessage(name: String, type: String) -> Bool {
        switch AttachmentContent.mimeType(type) {
        case "message/rfc822", "message/global":
            return true
        case "", "application/octet-stream", "application/unknown", "binary/octet-stream":
            // The whole name's extension, as the engine takes it: never one cut short for showing.
            return (name as NSString).pathExtension.lowercased() == "eml"
        default:
            return false
        }
    }

    /// What Quick Look may show, by the extension of the file it is handed: documents, pictures,
    /// plain text, audio and video. Anything else (HTML, SVG, XML, web archives, unknown kinds) is
    /// never handed to it, since it could render it in a web view of its own.
    static let quickLookExtensions: Set<String> = [
        "pdf", "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp",
        "txt", "csv", "rtf",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "odt", "ods", "odp",
        "mp3", "m4a", "aac", "wav", "aiff", "mp4", "m4v", "mov"
    ]

    /// By the bytes and the declared type, never by the sender's name: HTML (by type or name) in the
    /// locked web view, Quick Look only for a verified safe kind, text for text, and anything else
    /// is not shown.
    static func presentation(_ attachment: MailAttachmentData) -> Presentation {
        if isMessage(name: attachment.name, type: attachment.type) { return .message }
        let type = AttachmentContent.mimeType(attachment.type)
        let fileExtension = (safeName(attachment.name).lowercased() as NSString).pathExtension
        if type == "text/html" || ["html", "htm", "shtml"].contains(fileExtension) {
            return .lockedWeb
        }
        let markupTypes = ["image/svg+xml", "application/xml", "text/xml", "application/xhtml+xml"]
        if markupTypes.contains(type) || type.hasSuffix("+xml") {
            return .text
        }
        if AttachmentContent.quickLookExtension(for: attachment) != nil { return .quickLook }
        // A file of no kind shown here is never shown as its text: it is offered to another app.
        return .opaque
    }

    /// Locked while the device is: file protection is the iPhone's. macOS refuses the option for
    /// a temporary file, so there (the package's tests) the file is written without it.
    private static var protection: Data.WritingOptions {
        #if os(iOS)
            [.atomic, .completeFileProtection]
        #else
            [.atomic]
        #endif
    }

    static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("attachments", isDirectory: true)
    }

    /// Writes the attachment for Quick Look, in a folder of its own; the files other windows show
    /// are left to them (`AttachmentFileScope` removes each window's own).
    static func write(_ attachment: MailAttachmentData) -> URL? {
        guard let fileExtension = AttachmentContent.quickLookExtension(for: attachment) else { return nil }
        let directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        // The sender's name is the title Quick Look shows; the extension is the verified kind's.
        var stem = (safeName(attachment.name) as NSString).deletingPathExtension
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        // A name is at most 255 bytes of UTF-8 on the file system, which counts bytes, not characters.
        while stem.utf8.count > 200 { stem.removeLast() }
        let url = directory.appendingPathComponent((stem.isEmpty ? "attachment" : stem) + "." + fileExtension)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try attachment.data.write(to: url, options: protection)
            return url
        } catch {
            return nil
        }
    }

    /// Writes the attachment as a file of the sender's name for sharing it on, never for opening: on
    /// the Mac quarantined, as a file from mail, so the system asks before it opens it as a program.
    static func writeForSharing(_ attachment: MailAttachmentData) throws -> URL {
        let directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(safeName(attachment.name))
        #if os(macOS)
            try writeDropped(attachment, to: url)
        #else
            try attachment.data.write(to: url, options: protection)
        #endif
        return url
    }

    /// Removes the folder of one file written here (`write`, `writeForSharing`); the files left from
    /// before are swept at launch (`LaunchCleanup`).
    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    /// The file's own name without anything that would leave the folder or turn the text around
    /// it, and short enough for the file system, which counts a name's bytes (255 of UTF-8), not
    /// its characters: the end of a long stem goes, the extension stays.
    static func safeName(_ name: String) -> String {
        let cleaned = name.withoutBidiControls.map { "/\\:\0".contains($0) ? "_" : $0 }
        let text = String(String(cleaned).prefix(120)).trimmingCharacters(in: .whitespaces)
        let named = text.isEmpty || text.hasPrefix(".") ? "attachment" + text : text
        // Trimmed again once cut: the cut may end the name right after a space.
        return cappedInBytes(named).trimmingCharacters(in: .whitespaces)
    }

    /// The most bytes of a name written: under the file system's 255, with room to spare.
    static let nameBytes = 200

    /// `name` cut to `nameBytes` of UTF-8, the extension kept when it is short.
    private static func cappedInBytes(_ name: String) -> String {
        guard name.utf8.count > nameBytes else { return name }
        let fileExtension = (name as NSString).pathExtension
        let keepsExtension = !fileExtension.isEmpty && fileExtension.utf8.count <= 16
        var stem = keepsExtension ? (name as NSString).deletingPathExtension : name
        let room = nameBytes - (keepsExtension ? fileExtension.utf8.count + 1 : 0)
        // Bounded: each pass takes one character off a name of at most 120.
        while stem.utf8.count > room, !stem.isEmpty { stem.removeLast() }
        return keepsExtension ? stem + "." + fileExtension : stem
    }

    static func icon(_ mimeType: String) -> String {
        let type = mimeType.lowercased()
        if type.hasPrefix("image/") { return "photo" }
        if type == "application/pdf" { return "doc.richtext" }
        if type.hasPrefix("text/") { return "doc.text" }
        if type.contains("zip") { return "doc.zipper" }
        if type.contains("calendar") { return "calendar" }
        return "doc"
    }
}

/// The attachment files one place (a window's opener, a sheet's share) wrote: the Quick Look file
/// it shows, replaced by the next one it opens, and the files it shared. Closed, all of them go, so
/// an attachment's bytes (a decrypted one's too) are on disk only while they are shown or shared;
/// another window's files are never touched.
final class AttachmentFileScope: Sendable {
    private let files = Mutex<(shown: URL?, shared: [URL])>((nil, []))

    /// Writes the attachment for Quick Look; the one this scope showed before goes.
    func write(_ attachment: MailAttachmentData) -> URL? {
        guard let url = AttachmentFiles.write(attachment) else { return nil }
        let previous = files.withLock { files in
            defer { files.shown = url }
            return files.shown
        }
        if let previous { AttachmentFiles.remove(previous) }
        return url
    }

    /// Writes the attachment for sharing it on (`AttachmentFiles.writeForSharing`), kept until closed.
    func writeForSharing(_ attachment: MailAttachmentData) throws -> URL {
        let url = try AttachmentFiles.writeForSharing(attachment)
        files.withLock { $0.shared.append(url) }
        return url
    }

    /// The Quick Look file was closed: it goes.
    func closeShown() {
        if let shown = files.withLock({ files in
            defer { files.shown = nil }
            return files.shown
        }) {
            AttachmentFiles.remove(shown)
        }
    }

    /// Removes every file this scope wrote.
    func close() {
        let all = files.withLock { files in
            defer { files = (nil, []) }
            return (files.shown.map { [$0] } ?? []) + files.shared
        }
        for url in all { AttachmentFiles.remove(url) }
    }

    deinit { close() }
}
