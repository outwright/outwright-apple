// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import ImageIO
public import OutwrightClient
import UniformTypeIdentifiers

extension ComposeModel {
    /// Why a file was not attached.
    public enum AttachProblem: Sendable, Equatable {
        case tooLarge, unreadable
    }

    /// The files of one pick that were not attached, counted by why, for one alert.
    public struct AttachFailures: Sendable, Equatable {
        public var tooLarge = 0
        public var unreadable = 0
        /// Files past the most taken at once (`filesAtOnce`).
        public var pastTheLimit = 0

        public var isEmpty: Bool { tooLarge == 0 && unreadable == 0 && pastTheLimit == 0 }

        mutating func count(_ problem: AttachProblem?) {
            switch problem {
            case .tooLarge: tooLarge += 1
            case .unreadable: unreadable += 1
            case nil: break
            }
        }
    }

    /// The most files attached from one pick.
    static let filesAtOnce = 20

    /// Attaches the files picked (the first `filesAtOnce`), and counts those that weren't.
    func attachFiles(_ urls: [URL]) async -> AttachFailures {
        var failed = AttachFailures(pastTheLimit: max(urls.count - Self.filesAtOnce, 0))
        for url in urls.prefix(Self.filesAtOnce) {
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            failed.count(await attachFile(url, filename: url.lastPathComponent, mimeType: type))
        }
        return failed
    }

    /// Adds the file at `url`, read away from the main actor and only as far as the room left
    /// allows: a picture in the text at the caret (`addPicture`), anything else attached; nil when
    /// it was added.
    func attachFile(_ url: URL, filename: String, mimeType: String) async -> AttachProblem? {
        let room = attachmentRoom
        attachmentsBeingRead += 1
        defer { attachmentsBeingRead -= 1 }
        let outcome = await Task.detached(priority: .userInitiated) { () -> AttachmentReader.Outcome in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return AttachmentReader.read(url, limit: room)
        }.value
        switch outcome {
        case .read(let data):
            // Sent or closed meanwhile: there is nothing left to add it to, and nobody to tell.
            guard takesAttachments else { return nil }
            let added = addPicture(MailAttachmentData(name: filename, type: mimeType, data: data))
            return added ? nil : .tooLarge
        case .tooLarge:
            return .tooLarge
        case .unreadable:
            return .unreadable
        }
    }

    /// Attaches a photo or video from the library, named for when it was added ("Photo 2026-11-16
    /// 12.30.05.jpg", a number after it when that is taken). HEIC, which not every reader shows, goes
    /// as JPEG, made away from the main actor.
    func attachPhoto(_ url: URL, type: UTType?, at date: Date) async -> AttachProblem? {
        let isVideo = type?.conforms(to: .movie) ?? false
        guard let type, type.conforms(to: .heic) || type.conforms(to: .heif) else {
            let given = type?.preferredFilenameExtension ?? (url.pathExtension.isEmpty ? "jpg" : url.pathExtension)
            let suffix = type?.conforms(to: .jpeg) == true ? "jpg" : given
            let name = mediaName(isVideo ? "Video" : "Photo", suffix: suffix, at: date)
            let mimeType = type?.preferredMIMEType ?? "application/octet-stream"
            return await attachFile(url, filename: name, mimeType: mimeType)
        }
        // The JPEG is about as large as the HEIC or larger: a HEIC past the room can't fit.
        let room = attachmentRoom
        attachmentsBeingRead += 1
        defer { attachmentsBeingRead -= 1 }
        let made = await Task.detached(priority: .userInitiated) { () -> Result<Data, AttachError> in
            switch AttachmentReader.read(url, limit: room) {
            case .read(let data): Self.jpeg(from: data).map { .success($0) } ?? .failure(.unreadable)
            case .tooLarge: .failure(.tooLarge)
            case .unreadable: .failure(.unreadable)
            }
        }.value
        switch made {
        case .success(let jpeg): return attachShot(jpeg, at: date)
        case .failure(let error): return error.problem
        }
    }

    /// Adds a JPEG taken with the camera (or made of a HEIC), named for when it was added: in the
    /// text at the caret (`addPicture`).
    func attachShot(_ jpeg: Data, at date: Date) -> AttachProblem? {
        guard takesAttachments else { return nil }
        let name = mediaName("Photo", suffix: "jpg", at: date)
        let attachment = MailAttachmentData(name: name, type: "image/jpeg", data: jpeg)
        return addPicture(attachment) ? nil : .tooLarge
    }

    /// "Photo 2026-11-16 12.30.05.jpg", or "… 2.jpg" and on when an attachment has that name.
    func mediaName(_ word: String, suffix: String, at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = L10n.string(word, locale: locale) + " " + formatter.string(from: date)
        let taken = Set(attachments.map { $0.name.lowercased() })
        for number in 1...999 {
            let name = (number == 1 ? base : "\(base) \(number)") + "." + suffix
            if !taken.contains(name.lowercased()) { return name }
        }
        return "\(base) \(UUID().uuidString).\(suffix)"
    }

    /// Why a photo could not be made, carried out of the conversion.
    enum AttachError: Error {
        case tooLarge, unreadable

        var problem: AttachProblem { self == .tooLarge ? .tooLarge : .unreadable }
    }

    /// The most pixels on a converted photo's longer side, so memory stays bounded.
    nonisolated static let maxPixels = 4_096

    /// A picture as JPEG at quality 0.85, turned upright and at most `maxPixels` on its longer side.
    nonisolated static func jpeg(from data: Data, maxPixels: Int = ComposeModel.maxPixels) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0
        else { return nil }
        let size = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, size) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    /// Room left for attachments, in bytes.
    var attachmentRoom: Int {
        max(attachmentLimit - attachmentBytes, 0)
    }

    /// The message still takes files: not finished, and no send has taken its attachments.
    var takesAttachments: Bool { !isFinished && !attachmentsTaken }

    /// Adds a file, unless the message would grow past 25 MB of attachments or no longer takes files.
    @discardableResult
    public func attach(_ attachment: MailAttachmentData) -> Bool {
        guard takesAttachments, attachmentBytes + attachment.data.count <= attachmentLimit else { return false }
        attachments.append(attachment)
        return true
    }

    /// The bytes of the files that go and of the quote's pictures, which go with the message under
    /// the same limit (the engine fits the quote's pictures in the room the files leave). A picture
    /// taken out of the text doesn't go, so it takes no room.
    var attachmentBytes: Int {
        attachments.reduce(quoted?.pictures ?? 0) { goes($1) ? $0 + $1.data.count : $0 }
    }

    /// What didn't fit, once: the sheet says it, and it is not said again.
    func takeLeftOut() -> AttachFailures {
        defer { leftOut = AttachFailures() }
        return leftOut
    }
}
