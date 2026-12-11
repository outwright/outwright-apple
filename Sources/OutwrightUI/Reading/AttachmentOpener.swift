// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI
import QuickLook
import UniformTypeIdentifiers
#if os(macOS)
    import AppKit
#endif

extension View {
    /// Opens the attachment set in `request` the way a message's are opened: Quick Look for the safe
    /// kinds, HTML in the locked web view, markup as its text (`AttachmentFiles.presentation`); the
    /// request is cleared once taken. A Quick Look file that can't be written is said in
    /// `unavailable` where the view has its own line for it, else in an alert.
    func opensAttachment(_ request: Binding<ShownAttachment?>, unavailable: Binding<Bool>? = nil) -> some View {
        modifier(AttachmentOpener(request: request, unavailable: unavailable))
    }
}

private struct AttachmentOpener: ViewModifier {
    @Binding var request: ShownAttachment?
    /// Where the view says an attachment couldn't be had; nil: the alert says it.
    let unavailable: Binding<Bool>?
    /// Quick Look's file couldn't be written, said in the alert.
    @State private var notWritten = false
    @Environment(AppModel.self) private var app: AppModel?
    @State private var previewURL: URL?
    /// The Quick Look files this opener wrote, removed when closed; other windows' are theirs.
    @State private var files = AttachmentFileScope()
    /// An attachment open in a sheet of its own (HTML, markup, or a file offered to another app; never
    /// Quick Look).
    @State private var shown: ShownAttachment?
    /// An attached message open in a sheet of its own, read by the engine.
    @State private var attached: AttachmentSource?

    func body(content: Content) -> some View {
        content
            .quickLookPreview($previewURL)
            .sheet(
                item: $shown, onDismiss: { app?.openPending() },
                content: { AttachmentSheet(shown: $0).sheetSize(.card) })
            .sheet(
                item: $attached, onDismiss: { app?.openPending() },
                content: { AttachedMessageSheet(source: $0).sheetSize(.card) })
            .closesForEvents(isOpen: shown != nil || attached != nil) { (shown, attached) = (nil, nil) }
            .alert(Text(ui: "This attachment couldn't be loaded. Try again."), isPresented: $notWritten) {
                Button { notWritten = false } label: { Text(ui: "OK") }
            }
            .onChange(of: previewURL) { _, new in
                if new == nil { files.closeShown() }
            }
            // Not removed on disappearing: Quick Look may still show it. The next one opened replaces it.
            .onChange(of: request?.id) { _, id in
                guard id != nil, let taken = request else { return }
                request = nil
                switch AttachmentRoute(taken, write: files.write) {
                case .quickLook(let url):
                    unavailable?.wrappedValue = false
                    previewURL = url
                case .notWritten:
                    if let unavailable { unavailable.wrappedValue = true } else { notWritten = true }
                case .attached(let source):
                    attached = source
                case .sheet:
                    shown = taken
                }
            }
    }
}

/// Where an attachment came from: the engine's id of its message (an attached message's own id
/// too) and its number there.
struct AttachmentSource: Identifiable, Hashable {
    let message: String
    let index: Int
    var id: String { message + "#" + String(index) }
}

/// An attachment shown by Outwright itself.
struct ShownAttachment: Identifiable {
    let id = UUID()
    let attachment: MailAttachmentData
    /// How it is shown (`AttachmentFiles.presentation`), found once.
    let presentation: AttachmentFiles.Presentation
    /// The attachment's bytes as text (UTF-8, anything else replaced), at most 2 MB of it, read
    /// once; empty for what Quick Look shows, what goes to another app and an attached message.
    let text: String
    /// The message it came with, when the engine holds it: an attached message is read from there.
    let source: AttachmentSource?

    init(file: MailAttachmentData, from source: AttachmentSource? = nil) {
        attachment = file
        self.source = source
        presentation = AttachmentFiles.presentation(file)
        text = switch presentation {
        // What Quick Look shows, and what goes to another app (an attached message without the
        // engine's message among them), is not read as text.
        case .quickLook, .opaque, .message: ""
        // swiftlint:disable:next optional_data_string_conversion
        case .lockedWeb, .text: String(decoding: file.data.prefix(2 << 20), as: UTF8.self)
        }
    }

    /// An attached message, opened from its message without its bytes.
    init(message source: AttachmentSource, name: String, type: String) {
        attachment = MailAttachmentData(name: name, type: type, data: Data())
        self.source = source
        presentation = .message
        text = ""
    }
}

/// A file handed to another app through the system's sheet (the iPhone and iPad), as a file of the
/// sender's name, never opened here.
struct SharedFile: Transferable {
    let attachment: MailAttachmentData
    /// Where the file is written, removed when the sheet that shares it closes.
    let files: AttachmentFileScope

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { file in
            SentTransferredFile(try file.files.writeForSharing(file.attachment))
        }
    }
}

/// HTML in the locked web view, as a message is shown; markup (SVG, XML) as its text, which can be
/// shared; a file of no kind shown here offered to another app.
private struct AttachmentSheet: View {
    let shown: ShownAttachment
    /// The files shared from the sheet, removed when it closes.
    @State private var files = AttachmentFileScope()
    @State private var height: CGFloat = 400
    @State private var webUnavailable = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(Text(verbatim: shown.attachment.name.withoutBidiControls))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text(ui: "Done") }
                }
                ToolbarItem {
                    if !opensElsewhere {
                        ShareLink(item: shown.text)
                    }
                }
            }
        }
        .onDisappear { files.close() }
    }

    /// A file Outwright does not show: offered to another app.
    private var opensElsewhere: Bool { shown.presentation == .opaque || shown.presentation == .message }

    @ViewBuilder private var content: some View {
        if shown.presentation == .lockedWeb, !webUnavailable {
            LockedWebView(
                html: shown.text, source: shown.id, pictures: [:], allowRemote: false, dark: colorScheme == .dark,
                adaptsColors: true,
                height: $height, onLink: { _ in }, onUnavailable: { webUnavailable = true }
            )
            .id(colorScheme)
            .frame(height: height)
        } else if opensElsewhere {
            OpensElsewhere(attachment: shown.attachment, files: files)
                .padding(16)
        } else {
            plain
        }
    }

    private var plain: some View {
        Text(verbatim: shown.text)
            .font(.system(.footnote, design: .monospaced))
            .textSelection(.enabled)
            .padding(16)
    }
}

/// A file Outwright does not open, said so, and offered to another app: on the iPhone and iPad
/// through the system's sheet of apps; on the Mac in the app the system opens it with, else shown
/// in the Finder to open with another. On the Mac it is written quarantined, as a file from mail, so
/// the system asks before it opens it as a program.
struct OpensElsewhere: View {
    let attachment: MailAttachmentData
    /// Where the iPhone's copy is written, removed when the sheet closes.
    let files: AttachmentFileScope

    #if os(macOS)
        /// The file written for the other app, opened again from there.
        @State private var written: URL?
        /// It could not be written.
        @State private var failed = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(ui: "Outwright can't open this file.")
                .foregroundStyle(.secondary)
            #if os(macOS)
                Button { openOnTheMac() } label: { Text(ui: "Open in Another App") }
                    .buttonStyle(.borderedProminent)
                if failed {
                    Text(ui: "This attachment couldn't be loaded. Try again.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                }
            #else
                ShareLink(
                    item: SharedFile(attachment: attachment, files: files),
                    preview: SharePreview(attachment.name.withoutBidiControls)
                ) {
                    Text(ui: "Open in Another App")
                }
                .buttonStyle(.borderedProminent)
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    #if os(macOS)
        /// Written once, away from the main thread, where the other app can read it after this
        /// sheet closes (the files left from before are removed at the next launch); opened again
        /// from there.
        private func openOnTheMac() {
            Task {
                let url: URL
                if let written, FileManager.default.fileExists(atPath: written.path) {
                    url = written
                } else {
                    let file = attachment
                    let writing = Task.detached { try AttachmentFiles.writeForSharing(file) }
                    guard let new = try? await writing.value else {
                        failed = true
                        return
                    }
                    url = new
                    written = new
                }
                failed = false
                if !NSWorkspace.shared.open(url) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
    #endif
}
