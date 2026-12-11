// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// What is written (`mail.write`'s and `mail.compose`'s `kind`).
public enum ComposeKind: String, Sendable, Equatable {
    case new, reply, replyAll, forward, draft
}

/// What a message is sent with (`mail.write`'s `protect`): plain, signed, encrypted unsigned, or
/// encrypted and signed.
public enum MessageProtect: String, Sendable, Equatable {
    case none, sign, encrypt, both
}

/// The message a written one starts from came encrypted (`mail.compose`'s `original`).
public enum OriginalProtection: String, Sendable, Equatable {
    /// Opened here.
    case decrypted
    /// It could not be opened here.
    case failed
}

/// A file a message starts with (a forward's, a draft's): `index` is what `mail.attachment` takes
/// for the message it starts from; `contentID` is a picture's in the starting message's own text
/// (what its HTML's cid: names), nil for a file.
public struct ComposeFile: Sendable, Equatable, Decodable {
    public var index: Int
    public var name: String
    public var type: String
    public var size: Int
    public var contentID: String?

    public init(index: Int, name: String, type: String, size: Int, contentID: String? = nil) {
        self.index = index
        self.name = name
        self.type = type
        self.size = size
        self.contentID = contentID
    }

    enum CodingKeys: String, CodingKey {
        case index, name, type, size
        case contentID = "content_id"
    }

    public init(from decoder: any Decoder) throws {
        let file = try decoder.container(keyedBy: CodingKeys.self)
        index = try file.decode(Int.self, forKey: .index)
        name = try file.decode(String.self, forKey: .name)
        type = try file.decode(String.self, forKey: .type)
        size = try file.decode(Int.self, forKey: .size)
        let id = (try? file.decodeIfPresent(String.self, forKey: .contentID)) ?? nil
        contentID = id?.isEmpty == false ? id : nil
    }
}

/// The quoted original as the compose screen shows it: its header lines and its text.
public struct ComposeQuote: Sendable, Equatable, Decodable {
    public var header: [String]
    public var text: String
    /// How many bytes the quote's pictures take, counted with the files against the limit.
    public var pictures: Int

    public init(header: [String], text: String, pictures: Int = 0) {
        self.header = header
        self.text = text
        self.pictures = pictures
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        header = try container.decode([String].self, forKey: .header)
        text = try container.decode(String.self, forKey: .text)
        pictures = max(try container.decodeIfPresent(Int.self, forKey: .pictures) ?? 0, 0)
    }

    enum CodingKeys: String, CodingKey { case header, text, pictures }
}

/// A message as the engine would start it (`mail.compose`), nothing kept: who it is from and to,
/// its subject, the owner's part (the account's signature under it), the quote shown under the
/// editor and the files it starts with.
public struct ComposeStart: Sendable, Equatable, Decodable {
    public var account: String
    /// The address it goes out from: the account's own or one of its extra ones; nil when the
    /// engine did not say.
    public var from: MailAddress?
    public var to: [MailAddress]
    public var cc: [MailAddress]
    public var bcc: [MailAddress]
    public var subject: String
    public var text: String
    /// The owner's part as HTML, when it has any (a signature, links): the signature in it sits in
    /// `<div id="Signature">`.
    public var html: String?
    /// The account's signature as it goes under the text; empty when none.
    public var signature: String
    /// The same as HTML, its links the engine's: what goes in the marked element when another
    /// account or address is chosen; empty when none, or when the engine did not say.
    public var signatureHTML: String
    /// The owner's part may show its pictures from the web (a new message, the owner's own, a
    /// sender whose pictures are downloaded); false when the engine did not say.
    public var remotePictures: Bool
    public var quote: ComposeQuote?
    public var files: [ComposeFile]
    /// The original's files and pictures that did not fit under the limit.
    public var leftOut: Int
    /// A reply whose original could not be had: it starts without the quote.
    public var unquoted: Bool
    /// It answers a message.
    public var reply: Bool
    /// It carries a calendar part (an answer to an invitation): never protected.
    public var calendar: Bool
    /// What it would go with as things stand; nil when the engine did not say.
    public var protect: MessageProtect?
    public var original: OriginalProtection?
    /// The address a draft was kept from when it is no longer one of the account's: it goes from
    /// `from` instead.
    public var fromGone: String?

    public init(
        account: String, from: MailAddress? = nil, to: [MailAddress] = [], cc: [MailAddress] = [],
        bcc: [MailAddress] = [], subject: String = "",
        text: String = "", html: String? = nil, signature: String = "", signatureHTML: String = "",
        remotePictures: Bool = false, quote: ComposeQuote? = nil,
        files: [ComposeFile] = [], leftOut: Int = 0, unquoted: Bool = false, reply: Bool = false,
        calendar: Bool = false, protect: MessageProtect? = nil, original: OriginalProtection? = nil,
        fromGone: String? = nil
    ) {
        self.account = account
        self.fromGone = fromGone
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.text = text
        self.html = html
        self.signature = signature
        self.signatureHTML = signatureHTML
        self.remotePictures = remotePictures
        self.quote = quote
        self.files = files
        self.leftOut = leftOut
        self.unquoted = unquoted
        self.reply = reply
        self.calendar = calendar
        self.protect = protect
        self.original = original
    }

    enum CodingKeys: String, CodingKey {
        case account, from, to, cc, bcc, subject, text, html, signature, quote, files, unquoted, reply,
            calendar, protect, original
        case signatureHTML = "signature_html"
        case remotePictures = "remote_pictures"
        case leftOut = "left_out"
        case fromGone = "from_gone"
    }

    public init(from decoder: any Decoder) throws {
        let start = try decoder.container(keyedBy: CodingKeys.self)
        account = try start.decodeIfPresent(String.self, forKey: .account) ?? ""
        from = try? start.decodeIfPresent(MailAddress.self, forKey: .from)
        to = try start.decodeIfPresent([MailAddress].self, forKey: .to) ?? []
        cc = try start.decodeIfPresent([MailAddress].self, forKey: .cc) ?? []
        bcc = try start.decodeIfPresent([MailAddress].self, forKey: .bcc) ?? []
        subject = try start.decodeIfPresent(String.self, forKey: .subject) ?? ""
        text = try start.decodeIfPresent(String.self, forKey: .text) ?? ""
        html = try start.decodeIfPresent(String.self, forKey: .html).flatMap { $0.isEmpty ? nil : $0 }
        signature = try start.decodeIfPresent(String.self, forKey: .signature) ?? ""
        signatureHTML = try start.decodeIfPresent(String.self, forKey: .signatureHTML) ?? ""
        remotePictures = try start.decodeIfPresent(Bool.self, forKey: .remotePictures) ?? false
        quote = try start.decodeIfPresent(ComposeQuote.self, forKey: .quote)
        files = try start.decodeIfPresent([ComposeFile].self, forKey: .files) ?? []
        leftOut = max(try start.decodeIfPresent(Int.self, forKey: .leftOut) ?? 0, 0)
        let gone = (try? start.decodeIfPresent(String.self, forKey: .fromGone)) ?? nil
        fromGone = gone?.isEmpty == false ? gone : nil
        unquoted = try start.decodeIfPresent(Bool.self, forKey: .unquoted) ?? false
        reply = try start.decodeIfPresent(Bool.self, forKey: .reply) ?? false
        calendar = try start.decodeIfPresent(Bool.self, forKey: .calendar) ?? false
        protect = try start.decodeIfPresent(String.self, forKey: .protect).flatMap(MessageProtect.init(rawValue:))
        original = try start.decodeIfPresent(String.self, forKey: .original).flatMap(OriginalProtection.init(rawValue:))
    }
}

/// A file a message carries, its bytes with it; `contentID` is a picture's in the owner's own text,
/// as `mail.compose` listed it (`ComposeFile.contentID`), nil for a file.
public struct OutgoingFile: Sendable, Equatable {
    public var name: String
    public var type: String
    public var data: Data
    public var contentID: String?

    public init(name: String, type: String, data: Data, contentID: String? = nil) {
        self.name = name
        self.type = type
        self.data = data
        self.contentID = contentID
    }
}

/// A message as the owner made it, for `mail.write` with `whole`: what is given is the message,
/// and the engine adds the quote, the threading and the Message-ID.
public struct WriteRequest: Sendable, Equatable {
    public var kind: ComposeKind
    /// The message it starts from (a draft's own id once it is kept); nil for a new one.
    public var id: String?
    public var account: String?
    /// The address it goes out from, the account's own or one of its extra ones; nil: as the
    /// engine starts it.
    public var from: String?
    public var to: [MailAddress]
    public var cc: [MailAddress]
    public var bcc: [MailAddress]
    public var subject: String
    /// The owner's part as text; left out when `html` is given.
    public var text: String
    /// The owner's part as HTML, in the place of `text` (which the engine then makes from it).
    public var html: String?
    public var files: [OutgoingFile]
    public var send: Bool
    /// Nil: as the engine starts it (or, for a draft, as it was kept).
    public var protect: MessageProtect?

    public init(
        kind: ComposeKind, id: String? = nil, account: String? = nil, from: String? = nil, to: [MailAddress] = [],
        cc: [MailAddress] = [],
        bcc: [MailAddress] = [], subject: String = "", text: String = "", html: String? = nil,
        files: [OutgoingFile] = [], send: Bool = false, protect: MessageProtect? = nil
    ) {
        self.kind = kind
        self.id = id
        self.account = account
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.text = text
        self.html = html
        self.files = files
        self.send = send
        self.protect = protect
    }
}

/// What `mail.write` did: the draft kept, and whether it was queued to be sent.
public struct WriteAnswer: Sendable, Equatable, Decodable {
    public var draft: String
    public var sent: Bool

    public init(draft: String, sent: Bool) {
        self.draft = draft
        self.sent = sent
    }
}

/// A change waiting for the server (`mail.pending`).
public struct PendingChange: Sendable, Equatable, Decodable {
    public var id: String
    public var account: String
    /// The change, as the engine names it (`send`, `save_draft`, `move`, …).
    public var kind: String
    public var message: String?
    public var attempts: Int
    public var code: String?

    public init(
        id: String, account: String, kind: String, message: String? = nil, attempts: Int = 0, code: String? = nil
    ) {
        self.id = id
        self.account = account
        self.kind = kind
        self.message = message
        self.attempts = attempts
        self.code = code
    }

    /// A message queued to be sent.
    public var isSend: Bool { kind == "send" }
}

private struct People: Decodable, Sendable {
    let people: [MailAddress]
}

private struct Pending: Decodable, Sendable {
    let pending: [PendingChange]
}

private struct Uploaded: Decodable, Sendable {
    let upload: String
}

extension EngineClient {
    /// The most bytes of files a write carries inline; more go by upload (protocol.md, mail.write).
    static let inlineFiles = 1 << 20
    /// The most bytes of one upload piece (protocol.md, Transfers).
    static let uploadPiece = 512 << 10

    /// The message as the engine would start it, nothing kept (`mail.compose`).
    public func compose(_ kind: ComposeKind, id: String? = nil, account: String? = nil, from: String? = nil)
        async throws(ClientError) -> ComposeStart {
        var params = ["kind": kind.rawValue]
        if let id { params["id"] = id }
        if let account { params["account"] = account }
        if let from { params["from"] = from }
        return try await call("mail.compose", params, as: ComposeStart.self).value
    }

    /// Keeps the message as the owner made it as a draft, or queues it to be sent (`mail.write`
    /// with `whole`); `chosen` is the owner's yes to an `owner_choice`. The owner's part goes as
    /// `html` when there is HTML, else as `text`. Files over the inline limit go by upload first.
    public func write(_ message: WriteRequest, chosen: Bool = false) async throws(ClientError) -> WriteAnswer {
        var params: [String: String] = [
            "kind": message.kind.rawValue, "whole": "yes", "send": message.send ? "yes" : "no",
            "to": Self.recipients(message.to), "cc": Self.recipients(message.cc), "bcc": Self.recipients(message.bcc),
            "subject": message.subject
        ]
        if let html = message.html { params["html"] = html } else { params["text"] = message.text }
        if let id = message.id { params["id"] = id }
        if let account = message.account { params["account"] = account }
        if let from = message.from { params["from"] = from }
        if let protect = message.protect { params["protect"] = protect.rawValue }
        if !message.files.isEmpty { params["attachments"] = try await attachments(message.files) }
        return try await call("mail.write", params, chosen: chosen, as: WriteAnswer.self).value
    }

    /// The people the owner knows, correspondents first, then contacts (`mail.people`).
    public func people(limit: Int? = nil) async throws(ClientError) -> [MailAddress] {
        try await call("mail.people", limit.map { ["limit": String($0)] } ?? [:], as: People.self).value.people
    }

    /// The changes waiting for the server, of one account or of all (`mail.pending`).
    public func pending(account: String? = nil) async throws(ClientError) -> [PendingChange] {
        try await call("mail.pending", account.map { ["account": $0] } ?? [:], as: Pending.self).value.pending
    }

    /// A list as `mail.write` reads it: each address, a named one as `"Name" <email>`, split at commas.
    static func recipients(_ list: [MailAddress]) -> String {
        list.map { address in
            let name = (address.name ?? "").filter { $0 != "\"" && $0 != "\\" && !$0.isNewline }
            return name.isEmpty ? address.email : "\"\(name)\" <\(address.email)>"
        }.joined(separator: ", ")
    }

    /// `mail.write`'s `attachments`: inline while they are small together, else each one uploaded.
    private func attachments(_ files: [OutgoingFile]) async throws(ClientError) -> String {
        let inline = files.reduce(0) { $0 + $1.data.count } <= Self.inlineFiles
        var list: [JSONValue] = []
        for file in files {
            var entry: [String: JSONValue] = ["name": .string(file.name), "type": .string(file.type)]
            if let id = file.contentID { entry["content_id"] = .string(id) }
            if inline {
                entry["data"] = .string(file.data.base64EncodedString())
            } else {
                entry["upload"] = .string(try await upload(file.data))
            }
            list.append(.object(entry))
        }
        guard let data = JSONValue.array(list).data(), let text = String(data: data, encoding: .utf8) else {
            throw .malformed
        }
        return text
    }

    /// Hands the bytes to the engine piece by piece (`transfer.upload`); the upload that holds them.
    func upload(_ data: Data) async throws(ClientError) -> String {
        var upload: String?
        var offset = 0
        repeat {
            let piece = Data(data.dropFirst(offset).prefix(Self.uploadPiece))
            let end = offset + piece.count
            var params = ["offset": String(offset), "data": piece.base64EncodedString()]
            if let upload { params["upload"] = upload } else { params["size"] = String(data.count) }
            upload = try await call("transfer.upload", params, as: Uploaded.self).value.upload
            offset = end
        } while offset < data.count
        guard let upload else { throw .malformed }
        return upload
    }
}
