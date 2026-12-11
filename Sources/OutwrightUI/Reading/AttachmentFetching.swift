// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient

/// A message's attachments fetched from the engine to open them: the row of one being fetched shows
/// it, a tap on it meanwhile fetches nothing more, and one that couldn't be had is said.
@Observable @MainActor
final class AttachmentFetching {
    /// The indexes of the attachments being fetched.
    private var fetching: Set<Int> = []
    /// The last attachment asked for couldn't be had (fetched, or written for Quick Look).
    var unavailable = false

    func isFetching(_ index: Int) -> Bool {
        fetching.contains(index)
    }

    /// The attachment's bytes; nil when it couldn't be had (said in `unavailable`) or is being
    /// fetched already.
    func fetch(_ index: Int, of message: String, from app: AppModel?) async -> MailAttachmentData? {
        guard let app, !fetching.contains(index) else { return nil }
        fetching.insert(index)
        defer { fetching.remove(index) }
        guard let data = await app.attachment(message, index: index) else {
            // Cancelled (the message left), nothing is said.
            if !Task.isCancelled { unavailable = true }
            return nil
        }
        unavailable = false
        return data
    }
}

/// Where an attachment asked to be opened goes (`AttachmentFiles.presentation`).
enum AttachmentRoute {
    /// Quick Look, from the file written for it.
    case quickLook(URL)
    /// Quick Look's file couldn't be written: it is said, as an attachment that couldn't be had.
    case notWritten
    /// An attached message, read by the engine from the message it came with.
    case attached(AttachmentSource)
    /// A sheet of Outwright's own (HTML, markup, a file offered to another app).
    case sheet

    /// `write` writes Quick Look's file (`AttachmentFileScope.write`).
    init(_ taken: ShownAttachment, write: (MailAttachmentData) -> URL?) {
        switch taken.presentation {
        case .quickLook:
            self = write(taken.attachment).map(Self.quickLook) ?? .notWritten
        case .message:
            // Without the message it came with, only shared.
            self = taken.source.map(Self.attached) ?? .sheet
        case .lockedWeb, .text, .opaque:
            self = .sheet
        }
    }
}
