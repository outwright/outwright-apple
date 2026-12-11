// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// What reading asks of the engine beside a conversation's model: an attachment's bytes, and a
/// message opened or deleted by its engine id from outside the lists (a notice, the e2e sample).
extension AppModel {
    /// An attachment's bytes, from the engine (inline, or read through its download); nil when
    /// it could not be had.
    func attachment(_ message: String, index: Int) async -> MailAttachmentData? {
        await onEngine { client throws(ClientError) in try await client.attachment(message, index: index) }
    }

    /// A message attached to another, read as a message; nil when it could not be had.
    func attached(_ message: String, index: Int) async -> MailMessage? {
        await onEngine { client throws(ClientError) in try await client.attached(message, index: index) }
    }

    /// Opens a message by the engine's id, as a tapped notice does.
    public func openMessage(_ id: String) {
        messageToOpen = id
    }

    /// Stages the delete of a message by the engine's id, through the undo window.
    public func stageDelete(_ id: String, text: String) {
        pendingMail.stage([.delete([id])], hiding: [id], text: text)
    }
}
