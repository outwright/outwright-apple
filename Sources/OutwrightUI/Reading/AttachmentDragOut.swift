// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import SwiftUI
#if os(macOS)
import AppKit
import CoreServices
import UniformTypeIdentifiers
#endif

/// An attachment dragged out of a message (the Mac): the Finder is promised the file, which is read
/// from the engine and written where it is dropped only then. Nothing else of the message leaves
/// with it. A click that does not drag is the attachment's own (`open`); a right-click and the
/// pointer go through to it.
struct AttachmentDragOut: ViewModifier {
    let app: AppModel?
    let message: String
    let part: MailPart
    let open: () -> Void

    @ViewBuilder func body(content: Content) -> some View {
        #if os(macOS)
            if let app, app.capabilities.windows {
                let name = AttachmentFiles.safeName(part.name.isEmpty ? L10n.string("Attachment") : part.name)
                let (message, index) = (message, part.index)
                content.overlay {
                    AttachmentDragSource(click: open) {
                        AttachmentPromise(name: name) { await app.attachment(message, index: index) }
                    }
                }
            } else {
                content
            }
        #else
            content
        #endif
    }
}

#if os(macOS)
extension AttachmentFiles {
    /// Writes an attachment dropped in the Finder where the Finder asked, quarantined as an
    /// attachment from mail: mail is hostile, so the system asks before it opens the file as a
    /// program, as it does for one saved from any mail app or browser. A file that could not be
    /// quarantined is removed, never left unmarked.
    static func writeDropped(_ attachment: MailAttachmentData, to url: URL) throws {
        try attachment.data.write(to: url, options: [.withoutOverwriting])
        do {
            try quarantine(url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// Marks the file as an email attachment Outwright received (`com.apple.quarantine`).
    private static func quarantine(_ url: URL) throws {
        var properties: [String: Any] = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment as String,
            kLSQuarantineAgentNameKey as String: "Outwright"
        ]
        if let bundle = Bundle.main.bundleIdentifier {
            properties[kLSQuarantineAgentBundleIdentifierKey as String] = bundle
        }
        var values = URLResourceValues()
        values.quarantineProperties = properties
        var marked = url
        try marked.setResourceValues(values)
    }
}

/// The file the Finder is promised for an attachment dragged out: its name when the drag starts;
/// its bytes, read from the engine, written where it is dropped once it is.
final class AttachmentPromise: NSObject, NSFilePromiseProviderDelegate, Sendable {
    let name: String
    let load: @MainActor @Sendable () async -> MailAttachmentData?

    init(name: String, load: @escaping @MainActor @Sendable () async -> MailAttachmentData?) {
        self.name = name
        self.load = load
    }

    /// The type the Finder is promised, by the name's extension.
    var fileType: UTType { UTType(filenameExtension: (name as NSString).pathExtension) ?? .data }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        name
    }

    func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        let done = UncheckedDone(completionHandler)
        Task { @MainActor in
            guard let data = await load() else {
                done(CocoaError(.fileReadUnknown))
                return
            }
            do {
                try AttachmentFiles.writeDropped(data, to: url)
                done(nil)
            } catch {
                done(error)
            }
        }
    }
}

/// The promise's completion, called once from the main actor when the file is written, or not.
private struct UncheckedDone: @unchecked Sendable {
    let done: ((any Error)?) -> Void

    init(_ done: @escaping ((any Error)?) -> Void) {
        self.done = done
    }

    func callAsFunction(_ error: (any Error)?) {
        done(error)
    }
}

/// Over an attachment: a press that moves starts the drag of its file promise; one that does not
/// is a click (`click`). Only the left button's press stops here; everything else (a right-click,
/// the pointer, VoiceOver) reaches the attachment beneath.
private struct AttachmentDragSource: NSViewRepresentable {
    let click: () -> Void
    let promise: () -> AttachmentPromise

    func makeNSView(context: Context) -> AttachmentDragView {
        let view = AttachmentDragView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: AttachmentDragView, context: Context) {
        view.click = click
        view.promise = promise
    }
}

private final class AttachmentDragView: NSView, NSDraggingSource {
    var click: (() -> Void)?
    var promise: (() -> AttachmentPromise)?
    /// How far the pointer moves with the button down before it is a drag, not a click.
    private static let dragDistance: CGFloat = 4

    override func hitTest(_ point: NSPoint) -> NSView? {
        NSApp.currentEvent?.type == .leftMouseDown ? super.hitTest(point) : nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let start = event.locationInWindow
        // Bounded: a press ends with the button up, or as a drag.
        for _ in 0 ..< 100_000 {
            guard let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) else { return }
            if next.type == .leftMouseUp {
                click?()
                return
            }
            let moved = hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y)
            if moved >= Self.dragDistance {
                drag(from: event)
                return
            }
        }
    }

    private func drag(from event: NSEvent) {
        guard let promise = promise?() else { return }
        let provider = NSFilePromiseProvider(fileType: promise.fileType.identifier, delegate: promise)
        // The provider holds its delegate weakly: the drag keeps it through the provider.
        provider.userInfo = promise
        let item = NSDraggingItem(pasteboardWriter: provider)
        let icon = NSWorkspace.shared.icon(for: promise.fileType)
        let side: CGFloat = 32
        let point = convert(event.locationInWindow, from: nil)
        let frame = NSRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
        item.setDraggingFrame(frame, contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
}
#endif
