// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// What an attachment is, by its bytes and the type the message declares for it. The name the
/// sender gave it says nothing: it and the declared type are the sender's, the bytes are the file.
/// Only a kind Quick Look may be handed (`AttachmentFiles.quickLookExtensions`) is ever named.
enum AttachmentContent {
    /// The extension of the verified kind of a file Quick Look may show, chosen here and never taken
    /// from the sender's name; nil when the bytes are not a safe kind, or the declared type says
    /// they are something else.
    static func quickLookExtension(for attachment: MailAttachmentData) -> String? {
        let head = [UInt8](attachment.data.prefix(32))
        let type = mimeType(attachment.type)
        let name = nameExtension(attachment.name)
        let generic = genericTypes.contains(type)
        func agrees(_ types: [String]) -> Bool { generic || types.contains(type) }

        if let kind = sniffed(head) {
            return agrees(kind.types) ? kind.ext : nil
        }
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            return container(zipKinds, type: type, generic: generic, name: name)
        }
        if head.starts(with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) {
            return container(oleKinds, type: type, generic: generic, name: name)
        }
        let text: String? = switch type {
        case "text/csv": "csv"
        case "text/plain": "txt"
        default: generic && ["txt", "csv"].contains(name) ? name : nil
        }
        // A declared text type may carry a charset of its own (Latin-1, Windows-1252), which Quick Look reads.
        let utf16 = head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF])
        if let text, utf16 || looksLikeText(attachment.data, anyEncoding: true) { return text }
        return nil
    }

    /// The types that say nothing about what the bytes are (what download scripts and invoicing
    /// systems send for any file).
    private static let genericTypes: Set<String> = [
        "", "application/octet-stream", "binary/octet-stream", "application/binary", "application/unknown",
        "application/x-unknown", "application/download", "application/x-download", "application/force-download"
    ]

    /// Whether the start of the bytes is text: no NUL, no other control but tab, line breaks and form
    /// feed, and (unless `anyEncoding`, for a type that declares text and a charset of its own) valid
    /// UTF-8. Empty is text.
    static func looksLikeText(_ data: Data, anyEncoding: Bool = false) -> Bool {
        var bytes = [UInt8](data.prefix(8_192))
        if bytes.contains(0) { return false }
        let controls = bytes.contains { $0 < 0x20 && ![0x09, 0x0A, 0x0C, 0x0D].contains($0) }
        if controls { return false }
        if anyEncoding { return true }
        // A prefix may cut a character in two: allow up to three bytes of it.
        for _ in 0..<4 {
            if String(validating: bytes, as: UTF8.self) != nil { return true }
            if bytes.popLast() == nil { return true }
        }
        return false
    }

    // MARK: - Kinds

    private struct Kind {
        let ext: String
        let types: [String]
    }

    /// A kind whose bytes name it alone.
    /// `%PDF-` at the start, after a byte order mark or white space the readers of PDF allow.
    private static func pdfStart(_ bytes: [UInt8]) -> Bool {
        var rest = bytes[...]
        if rest.starts(with: [0xEF, 0xBB, 0xBF]) { rest = rest.dropFirst(3) }
        rest = rest.drop { [0x20, 0x09, 0x0A, 0x0D].contains($0) }
        return rest.starts(with: Array("%PDF-".utf8))
    }

    /// A Windows bitmap: "BM", the reserved words zero and a known header size, so text that happens
    /// to start with BM is not one.
    private static func isBitmap(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 18, bytes[0] == 0x42, bytes[1] == 0x4D, bytes[6..<10].allSatisfy({ $0 == 0 })
        else { return false }
        let size = Int(bytes[14]) | Int(bytes[15]) << 8 | Int(bytes[16]) << 16 | Int(bytes[17]) << 24
        return [12, 40, 52, 56, 64, 108, 124].contains(size)
    }

    /// Whether `text` stands in the bytes at `offset`.
    private static func has(_ bytes: [UInt8], _ offset: Int, _ text: String) -> Bool {
        let wanted = Array(text.utf8)
        return bytes.count >= offset + wanted.count && Array(bytes[offset..<(offset + wanted.count)]) == wanted
    }

    private static func sniffed(_ bytes: [UInt8]) -> Kind? {
        if pdfStart(bytes) { return Kind(ext: "pdf", types: ["application/pdf", "application/x-pdf"]) }
        if has(bytes, 0, "{\\rtf") { return Kind(ext: "rtf", types: ["application/rtf", "text/rtf"]) }
        return sniffedImage(bytes) ?? sniffedAudio(bytes) ?? sniffedMedia(bytes)
    }

    private static func sniffedImage(_ bytes: [UInt8]) -> Kind? {
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return Kind(ext: "png", types: ["image/png", "image/x-png"])
        }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) {
            return Kind(ext: "jpg", types: ["image/jpeg", "image/jpg", "image/pjpeg"])
        }
        if has(bytes, 0, "GIF87a") || has(bytes, 0, "GIF89a") { return Kind(ext: "gif", types: ["image/gif"]) }
        if has(bytes, 0, "RIFF") && has(bytes, 8, "WEBP") { return Kind(ext: "webp", types: ["image/webp"]) }
        if bytes.starts(with: [0x49, 0x49, 0x2A, 0x00]) || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) {
            return Kind(ext: "tif", types: ["image/tiff"])
        }
        if isBitmap(bytes) { return Kind(ext: "bmp", types: ["image/bmp", "image/x-ms-bmp"]) }
        return nil
    }

    private static func sniffedAudio(_ bytes: [UInt8]) -> Kind? {
        if has(bytes, 0, "RIFF") && has(bytes, 8, "WAVE") {
            return Kind(ext: "wav", types: ["audio/wav", "audio/x-wav", "audio/wave"])
        }
        if has(bytes, 0, "FORM") && (has(bytes, 8, "AIFF") || has(bytes, 8, "AIFC")) {
            return Kind(ext: "aiff", types: ["audio/aiff", "audio/x-aiff"])
        }
        if has(bytes, 0, "ID3") { return Kind(ext: "mp3", types: mp3Types) }
        // An audio frame: eleven bits of sync, a version other than the reserved one, then the layer.
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] & 0xE0 == 0xE0, (bytes[1] >> 3) & 3 != 1 {
            switch (bytes[1] >> 1) & 3 {
            case 1: return Kind(ext: "mp3", types: mp3Types)
            case 0: return Kind(ext: "aac", types: ["audio/aac", "audio/aacp", "audio/x-aac"])
            default: return nil
            }
        }
        return nil
    }

    private static func sniffedMedia(_ bytes: [UInt8]) -> Kind? {
        if has(bytes, 4, "ftyp") {
            let brand = bytes.count >= 12 ? String(bytes: bytes[8..<12], encoding: .utf8) ?? "" : ""
            return isoMedia(brand: brand)
        }
        // Old QuickTime files start with an atom, not a file type box.
        if ["moov", "mdat", "wide", "free"].contains(where: { has(bytes, 4, $0) }) {
            return Kind(ext: "mov", types: mediaTypes)
        }
        return nil
    }

    private static let mp3Types = ["audio/mpeg", "audio/mp3", "audio/x-mpeg", "audio/mpeg3"]

    /// What the media of an ISO base file (and QuickTime) are declared as: senders use these for
    /// each other's kinds (an Android recording is `mp42` with `audio/mp4`), so any of them agrees.
    private static let mediaTypes = [
        "video/quicktime", "video/mp4", "video/x-m4v", "audio/mp4", "audio/x-m4a", "audio/m4a", "audio/x-mp4",
        "application/mp4"
    ]

    private static func isoMedia(brand: String) -> Kind? {
        switch brand {
        case "heic", "heix", "hevc", "hevx", "mif1", "msf1":
            return Kind(ext: "heic", types: ["image/heic", "image/heif", "image/heic-sequence", "image/heif-sequence"])
        case "qt  ": return Kind(ext: "mov", types: mediaTypes)
        case "M4A ", "M4B ": return Kind(ext: "m4a", types: mediaTypes)
        case "M4V ": return Kind(ext: "m4v", types: mediaTypes)
        case "isom", "iso2", "iso4", "iso5", "iso6", "mp41", "mp42", "mp71", "avc1", "dash":
            return Kind(ext: "mp4", types: mediaTypes)
        default: return nil
        }
    }

    /// Office files: the container says they are an archive or a compound file, the declared type (or,
    /// when it is generic or another Office type, as senders mix them up, the name) says which
    /// document. A container is never a document by its name against a type of another family.
    private static func container(
        _ kinds: [(ext: String, type: String)], type: String, generic: Bool, name: String
    ) -> String? {
        if let found = kinds.first(where: { $0.type == type }) { return found.ext }
        if generic || officeTypes.contains(type), let found = kinds.first(where: { $0.ext == name }) {
            return found.ext
        }
        return nil
    }

    private static let officeTypes: Set<String> = Set((zipKinds + oleKinds).map(\.type)).union([
        "application/x-msexcel", "application/excel", "application/x-excel", "application/vnd.ms-word",
        "application/x-msword", "application/vnd.ms-office"
    ])

    private static let zipKinds: [(ext: String, type: String)] = [
        ("docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"),
        ("xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"),
        ("pptx", "application/vnd.openxmlformats-officedocument.presentationml.presentation"),
        ("odt", "application/vnd.oasis.opendocument.text"),
        ("ods", "application/vnd.oasis.opendocument.spreadsheet"),
        ("odp", "application/vnd.oasis.opendocument.presentation"),
        ("pages", "application/vnd.apple.pages"),
        ("numbers", "application/vnd.apple.numbers"),
        ("key", "application/vnd.apple.keynote")
    ]

    private static let oleKinds: [(ext: String, type: String)] = [
        ("doc", "application/msword"),
        ("xls", "application/vnd.ms-excel"),
        ("ppt", "application/vnd.ms-powerpoint")
    ]

    /// The declared type without parameters, lower case.
    static func mimeType(_ declared: String) -> String {
        let bare = declared.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        return bare.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func nameExtension(_ name: String) -> String {
        (AttachmentFiles.safeName(name) as NSString).pathExtension.lowercased()
    }
}
