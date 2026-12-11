// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// A message attached to another (a forwarded .eml), read by the engine as a message
/// (`mail.attached`) with the pictures its HTML shows by `cid:`. It is in no folder: it is only read.
@Observable @MainActor
final class AttachedMessageModel {
    @ObservationIgnored let app: AppModel
    /// The engine's id of the message it is attached to (an attached message's own id too).
    let source: String
    /// Its number among that message's attachments.
    let index: Int
    private(set) var message: MailMessage?
    private(set) var content: MessageContent?
    /// The engine could not read it as a message.
    private(set) var failed = false
    /// Its bytes, when the engine could not read it as a message but could give them: it is then
    /// only shared, as a file of no kind Outwright opens.
    private(set) var file: MailAttachmentData?

    init(app: AppModel, message: String, index: Int) {
        self.app = app
        source = message
        self.index = index
    }

    /// Reads it, its text shown first, then its pictures.
    func open() async {
        guard let message = await app.attached(source, index: index) else {
            failed = true
            file = await app.attachment(source, index: index)
            return
        }
        failed = false
        // Its HTML is looked through away from the main actor.
        var content = await Task.detached(priority: .userInitiated) { MessageContent(message) }.value
        let pictures = content.picturesToFetch
        content.picturesComing = !pictures.isEmpty
        self.message = message
        self.content = content
        guard !pictures.isEmpty else { return }
        let fetched = await MessageContent.fetchPictures(pictures, of: message.id, from: app)
        guard self.content?.source == content.source else { return }
        self.content?.pictures = fetched
        self.content?.picturesComing = false
    }
}
