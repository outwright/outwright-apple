// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// What the owner pastes or drops in the text: pictures go in it, other files are attached, and
/// pictures from the web are fetched to go in as the message's own. What could not be added is
/// counted for the toolbar's alert (`editorFailures`).
extension ComposeModel {
    /// Each picture becomes a file with a content id of its own, read and converted away from the
    /// main actor; one that is no picture, or doesn't fit, is left out and counted.
    func editorPasted(_ pictures: [EditorMessage.PastedPicture], failed: AttachFailures) async -> [String?] {
        guard takesAttachments else { return pictures.map { _ in nil } }
        attachmentsBeingRead += 1
        defer { attachmentsBeingRead -= 1 }
        let made = await Task.detached(priority: .userInitiated) { pictures.map { Self.inlinePicture($0.data) } }.value
        var failures = failed
        let ids = made.map { picture in
            guard let picture else {
                failures.count(.unreadable)
                return nil as String?
            }
            return addInline(picture, failures: &failures)
        }
        tell(failures)
        return ids
    }

    /// Files dropped in the text that are no pictures are attached, as a pick is.
    func editorDropped(_ files: [EditorMessage.DroppedFile], failed: AttachFailures) async {
        var failures = failed
        for file in files where takesAttachments {
            let added = attach(MailAttachmentData(name: file.name, type: file.type, data: file.data))
            if !added { failures.count(.tooLarge) }
        }
        tell(failures)
    }

    /// Pictures from the web pasted where such pictures are allowed are fetched (`PictureFetcher`)
    /// and go in the text as the message's own, as a message embeds its pictures; one that can't be
    /// had, or is no picture, is left out and counted.
    func editorFetched(_ urls: [URL?]) async -> [String?] {
        guard takesAttachments else { return urls.map { _ in nil } }
        attachmentsBeingRead += 1
        defer { attachmentsBeingRead -= 1 }
        let room = attachmentRoom
        let made = await Task.detached(priority: .userInitiated) {
            var made: [Result<InlinePicture, AttachError>] = []
            for url in urls {
                guard let url else {
                    made.append(.failure(.unreadable))
                    continue
                }
                switch await PictureFetcher.fetch(url, limit: min(room, EditorMessage.pictureBytes)) {
                case .success(let data):
                    made.append(Self.inlinePicture(data).map { .success($0) } ?? .failure(.unreadable))
                case .failure(let error): made.append(.failure(error))
                }
            }
            return made
        }.value
        var failures = AttachFailures()
        let ids = made.map { result in
            switch result {
            case .success(let picture):
                return addInline(picture, failures: &failures)
            case .failure(let error):
                failures.count(error.problem)
                return nil
            }
        }
        tell(failures)
        return ids
    }

    /// What the editor could not add, once: the toolbar says it, and it is not said again.
    func takeEditorFailures() -> AttachFailures {
        defer { editorFailures = AttachFailures() }
        return editorFailures
    }

    /// A picture made for the text, added with a content id of its own; nil, counted, when it doesn't fit.
    private func addInline(_ picture: InlinePicture, failures: inout AttachFailures) -> String? {
        guard takesAttachments else { return nil }
        let name = mediaName("Photo", suffix: picture.suffix, at: Date())
        guard let id = attachInline(MailAttachmentData(name: name, type: picture.type, data: picture.data)) else {
            failures.count(.tooLarge)
            return nil
        }
        return id
    }

    /// Adds what was not added to what the toolbar is to say.
    private func tell(_ failures: AttachFailures) {
        guard !failures.isEmpty, takesAttachments else { return }
        editorFailures.tooLarge += failures.tooLarge
        editorFailures.unreadable += failures.unreadable
        editorFailures.pastTheLimit += failures.pastTheLimit
    }
}
