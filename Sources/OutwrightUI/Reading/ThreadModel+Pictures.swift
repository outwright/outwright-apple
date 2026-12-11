// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// A message read from the engine: its content, the message, and the `cid:` pictures to fetch.
struct MessageRead {
    let content: MessageContent
    let message: MailMessage
    let pictures: [MailPart]
}

extension ThreadModel {
    /// Reads the message from the engine (which fetches a body not held), and finds the pictures its
    /// HTML shows by `cid:` to fetch (`pictures`): the content shows its text before they come.
    func read(_ id: String) async -> MessageRead? {
        guard let message = await app.onEngine({ client throws(ClientError) in try await client.read(id) }) else {
            return nil
        }
        // Its HTML is looked through away from the main actor.
        var content = await Task.detached(priority: .userInitiated) { MessageContent(message) }.value
        let pictures = content.picturesToFetch
        content.picturesComing = !pictures.isEmpty
        return MessageRead(content: content, message: message, pictures: pictures)
    }

    /// Fetches the message's `cid:` pictures, a few at a time, and adds them to its content in one
    /// change: those that did not come, or past `picturesTotalBytes`, are listed as files. Only
    /// to the content `source` they were fetched for: content read again meanwhile has its own.
    func addPictures(_ parts: [MailPart], to id: String, for source: UUID) async {
        guard !parts.isEmpty else { return }
        let pictures = await MessageContent.fetchPictures(parts, of: id, from: app)
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].content?.source == source
        else { return }
        items[index].content?.pictures = pictures
        items[index].content?.picturesComing = false
    }
}
