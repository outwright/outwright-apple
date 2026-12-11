// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// Pictures a message's HTML fetches from elsewhere, and whether they may be.
extension MessageContent {
    /// Whether Download pictures is offered: there are remote pictures and the content may fetch
    /// them (the engine's `allows_remote_content`: decrypted content that may have been changed on
    /// the way never does).
    public var offersRemotePictures: Bool {
        hasRemotePictures && (facts?.allowsRemoteContent ?? true)
    }
}

extension MessageContent {
    /// The parts its HTML shows by `cid:` to fetch: pictures of at most `pictureBytes`, the first
    /// `pictureLimit`, `picturesTotalBytes` in all as the parts say; the rest are listed as files.
    var picturesToFetch: [MailPart] {
        let shown = shownPictures
        let wanted = attachments.filter { part in
            guard part.type.lowercased().hasPrefix("image/"), let cid = part.contentID, part.size <= Self.pictureBytes
            else { return false }
            return shown.contains(CIDSchemeHandler.normalize(cid))
        }.prefix(Self.pictureLimit)
        var total = 0
        var pictures: [MailPart] = []
        for part in wanted where total + part.size <= Self.picturesTotalBytes {
            total += part.size
            pictures.append(part)
        }
        return pictures
    }

    /// One picture fetched, by its place among those asked for.
    private struct PictureRead: Sendable {
        let slot: Int
        let data: Data?
    }

    /// The most pictures of one message fetched at once.
    static let picturesAtOnce = 4

    /// Starts the fetch of one picture by its part index: called on the main actor as the fetch is
    /// begun, it gives what reads the bytes. A test's seam; the engine's by default.
    typealias PictureFetch = @MainActor (_ index: Int) -> @Sendable () async -> Data?

    /// The bytes of one of the message's parts; nil when the engine could not give them.
    @MainActor
    private static func picture(_ index: Int, of id: String, from app: AppModel) async -> Data? {
        await app.onEngine { client throws(ClientError) in try await client.attachment(id, index: index) }?.data
    }

    /// The pictures `parts` of the message `id` (an attached message's id too), fetched from the
    /// engine a few at a time, by their normalised Content-ID; those that did not come, or past
    /// `picturesTotalBytes`, are left out.
    @MainActor
    static func fetchPictures(
        _ parts: [MailPart], of id: String, from app: AppModel, fetch: PictureFetch? = nil
    ) async -> [String: CIDPicture] {
        let fetch = fetch ?? { index in { await picture(index, of: id, from: app) } }
        let indexes = parts.map(\.index)
        let fetched = await withTaskGroup(of: PictureRead.self) { group -> [Int: Data] in
            var found: [Int: Data] = [:]
            for slot in indexes.indices {
                if slot >= picturesAtOnce, let done = await group.next() { found[done.slot] = done.data }
                let read = fetch(indexes[slot])
                group.addTask { await PictureRead(slot: slot, data: read()) }
            }
            for await done in group { found[done.slot] = done.data }
            return found
        }
        var pictures: [String: CIDPicture] = [:]
        var total = 0
        for (slot, part) in parts.enumerated() {
            guard let cid = part.contentID, let data = fetched[slot], total + data.count <= picturesTotalBytes
            else { continue }
            total += data.count
            pictures[CIDSchemeHandler.normalize(cid)] = CIDPicture(type: part.type, data: data)
        }
        return pictures
    }
}
