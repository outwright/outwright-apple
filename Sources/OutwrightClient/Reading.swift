// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// Whether a message was protected on the way and opened here (protocol.md, A message the build's
/// protection opened); `unknown` for a word this client does not know.
public enum MailDecryption: String, Sendable, Equatable {
    case notEncrypted = "not_encrypted"
    case decrypted, failed, unreadable
    /// Encrypted only to keys of the owner's whose secret is not on this device.
    case keyNotHere = "key_not_here"
    case unknown
}

/// A message's signature as the engine found it; `unknown` for a word this client does not know.
public enum MailSignature: String, Sendable, Equatable {
    case none, valid, verified, invalid, uncheckable
    case notFromSender = "not_from_sender"
    case unknownKey = "unknown_key"
    case notVerified = "not_verified"
    case unknown
}

/// What opening a message through the build's protection found.
public struct MessageProtection: Sendable, Equatable {
    public var decryption: MailDecryption
    public var signature: MailSignature
    /// The fingerprint of the key or certificate that signed it (the message's text).
    public var signer: String?
    /// The protection that opened it (`openpgp`, `smime`), so its screens are shown.
    public var protection: String?
    /// Its pictures may be fetched once the owner asks.
    public var allowsRemoteContent: Bool
    public var resentBy: MailAddress?

    public init(
        decryption: MailDecryption, signature: MailSignature = .none, signer: String? = nil,
        protection: String? = nil, allowsRemoteContent: Bool = true, resentBy: MailAddress? = nil
    ) {
        self.decryption = decryption
        self.signature = signature
        self.signer = signer
        self.protection = protection
        self.allowsRemoteContent = allowsRemoteContent
        self.resentBy = resentBy
    }
}

/// One attachment of a message read: its index (what `mail.attachment` takes) and what it is, the
/// sender's words.
public struct MailPart: Sendable, Equatable, Decodable {
    public var index: Int
    public var name: String
    public var type: String
    public var size: Int
    public var inline: Bool
    /// Its Content-ID, what the HTML's `cid:` addresses name.
    public var contentID: String?
    /// The message's calendar part, which the meeting card stands for.
    public var calendar: Bool

    public init(
        index: Int, name: String, type: String, size: Int, inline: Bool = false, contentID: String? = nil,
        calendar: Bool = false
    ) {
        self.index = index
        self.name = name
        self.type = type
        self.size = size
        self.inline = inline
        self.contentID = contentID
        self.calendar = calendar
    }

    enum CodingKeys: String, CodingKey {
        case index, name, type, size, inline, calendar
        case contentID = "content_id"
    }

    public init(from decoder: any Decoder) throws {
        let part = try decoder.container(keyedBy: CodingKeys.self)
        index = try part.decode(Int.self, forKey: .index)
        name = try part.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try part.decodeIfPresent(String.self, forKey: .type) ?? ""
        size = max(0, try part.decodeIfPresent(Int.self, forKey: .size) ?? 0)
        inline = try part.decodeIfPresent(Bool.self, forKey: .inline) ?? false
        contentID = try part.decodeIfPresent(String.self, forKey: .contentID).flatMap { $0.isEmpty ? nil : $0 }
        calendar = try part.decodeIfPresent(Bool.self, forKey: .calendar) ?? false
    }
}

/// One header field of a message, unfolded, as it came (the sender's and the servers' text).
public struct MailHeaderField: Sendable, Equatable, Decodable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// A message as `mail.read` answers it: its headers, its text and HTML, its attachments and what
/// opening it found.
public struct MailMessage: Sendable, Equatable, Decodable {
    public var id: String
    public var thread: String
    public var account: String
    public var folder: String
    public var date: Date
    public var from: MailAddress
    public var to: [MailAddress]
    public var cc: [MailAddress]
    /// Who the owner's own copy of a sent message names as Bcc; empty for any other.
    public var bcc: [MailAddress]
    public var subject: String
    public var unread: Bool
    public var flagged: Bool
    /// Marked phishing: the server's `$Phishing`, or the owner reported it so.
    public var phishing: Bool
    public var text: String
    public var textShortened: Bool
    /// The HTML body as the sender wrote it; nil without one.
    public var html: String?
    public var attachments: [MailPart]
    /// What the build's protection found; nil for a message no protection opened.
    public var protection: MessageProtection?
    /// How it offers to leave its mailing list; nil where it offers none, or the field does not read.
    public var unsubscribe: MailUnsubscribe?
    /// Its pictures are downloaded without the owner asking: its sender is on the owner's list,
    /// and the engine found nothing that keeps them shut (Junk, Trash, Sent, Drafts, content changed
    /// on the way).
    public var picturesAllowed: Bool
    /// What Always download may offer for it, as the engine would keep it: the sender's address,
    /// and their domain unless the list refuses it (a mail provider everyone shares); nil where its
    /// pictures are never downloaded unasked. The sender's text.
    public var picturesAddress: String?
    public var picturesDomain: String?
    /// What is shown of them (the domain in Unicode); nil: the keys themselves. Never matched by.
    public var picturesAddressShown: String?
    public var picturesDomainShown: String?
    /// Shown from its parts, its text first: its whole message is on its way, and a `mail`
    /// broadcast names it once it has come (its attachments and pictures then readable).
    public var fromParts = false
    /// Every header field it came with, in their order.
    public var headers: [MailHeaderField] = []

    public init(
        id: String, thread: String = "", account: String = "", folder: String = "", date: Date = .distantPast,
        from: MailAddress = MailAddress(email: ""), to: [MailAddress] = [], cc: [MailAddress] = [],
        bcc: [MailAddress] = [], subject: String = "", unread: Bool = false, flagged: Bool = false,
        phishing: Bool = false, text: String = "", textShortened: Bool = false, html: String? = nil,
        attachments: [MailPart] = [],
        protection: MessageProtection? = nil, picturesAllowed: Bool = false, picturesAddress: String? = nil,
        picturesDomain: String? = nil, picturesAddressShown: String? = nil, picturesDomainShown: String? = nil,
        headers: [MailHeaderField] = []
    ) {
        self.id = id
        self.thread = thread
        self.account = account
        self.folder = folder
        self.date = date
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.unread = unread
        self.flagged = flagged
        self.phishing = phishing
        self.text = text
        self.textShortened = textShortened
        self.html = html
        self.attachments = attachments
        self.protection = protection
        self.picturesAllowed = picturesAllowed
        self.picturesAddress = picturesAddress
        self.picturesDomain = picturesDomain
        self.picturesAddressShown = picturesAddressShown
        self.picturesDomainShown = picturesDomainShown
        self.headers = headers
    }

    enum CodingKeys: String, CodingKey {
        case id, thread, account, folder, date, from, to, cc, bcc, subject, unread, flagged, phishing, text, html
        case attachments, headers
        case decryption, signature, signer, protection
        case textShortened = "text_shortened", allowsRemoteContent = "allows_remote_content", resentBy = "resent_by"
        case picturesAllowed = "pictures_allowed", picturesAddress = "pictures_address"
        case picturesDomain = "pictures_domain", picturesAddressShown = "pictures_address_shown"
        case picturesDomainShown = "pictures_domain_shown", fromParts = "from_parts", unsubscribe
    }

    public init(from decoder: any Decoder) throws {
        let message = try decoder.container(keyedBy: CodingKeys.self)
        id = try message.decode(String.self, forKey: .id)
        thread = try message.decodeIfPresent(String.self, forKey: .thread) ?? ""
        account = try message.decodeIfPresent(String.self, forKey: .account) ?? ""
        folder = try message.decodeIfPresent(String.self, forKey: .folder) ?? ""
        date = EngineDate.parse(try message.decodeIfPresent(String.self, forKey: .date) ?? "") ?? .distantPast
        from = try message.decodeIfPresent(MailAddress.self, forKey: .from) ?? MailAddress(email: "")
        to = try message.decodeIfPresent([MailAddress].self, forKey: .to) ?? []
        cc = try message.decodeIfPresent([MailAddress].self, forKey: .cc) ?? []
        bcc = try message.decodeIfPresent([MailAddress].self, forKey: .bcc) ?? []
        subject = try message.decodeIfPresent(String.self, forKey: .subject) ?? ""
        unread = try message.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        flagged = try message.decodeIfPresent(Bool.self, forKey: .flagged) ?? false
        phishing = try message.decodeIfPresent(Bool.self, forKey: .phishing) ?? false
        text = try message.decodeIfPresent(String.self, forKey: .text) ?? ""
        textShortened = try message.decodeIfPresent(Bool.self, forKey: .textShortened) ?? false
        html = try message.decodeIfPresent(String.self, forKey: .html).flatMap { $0.isEmpty ? nil : $0 }
        attachments = try message.decodeIfPresent([MailPart].self, forKey: .attachments) ?? []
        fromParts = try message.decodeIfPresent(Bool.self, forKey: .fromParts) ?? false
        headers = try message.decodeIfPresent([MailHeaderField].self, forKey: .headers) ?? []
        picturesAllowed = try message.decodeIfPresent(Bool.self, forKey: .picturesAllowed) ?? false
        unsubscribe = try? message.decodeIfPresent(MailUnsubscribe.self, forKey: .unsubscribe)
        picturesAddress = try message.decodeIfPresent(String.self, forKey: .picturesAddress)
            .flatMap { $0.isEmpty ? nil : $0 }
        picturesDomain = try message.decodeIfPresent(String.self, forKey: .picturesDomain)
            .flatMap { $0.isEmpty ? nil : $0 }
        picturesAddressShown = try message.decodeIfPresent(String.self, forKey: .picturesAddressShown)
            .flatMap { $0.isEmpty ? nil : $0 }
        picturesDomainShown = try message.decodeIfPresent(String.self, forKey: .picturesDomainShown)
            .flatMap { $0.isEmpty ? nil : $0 }
        if let word = try message.decodeIfPresent(String.self, forKey: .decryption) {
            protection = MessageProtection(
                decryption: MailDecryption(rawValue: word) ?? .unknown,
                signature: (try message.decodeIfPresent(String.self, forKey: .signature))
                    .map { MailSignature(rawValue: $0) ?? .unknown } ?? .none,
                signer: try message.decodeIfPresent(String.self, forKey: .signer).flatMap { $0.isEmpty ? nil : $0 },
                protection: try message.decodeIfPresent(String.self, forKey: .protection),
                allowsRemoteContent: try message.decodeIfPresent(Bool.self, forKey: .allowsRemoteContent) ?? false,
                resentBy: try message.decodeIfPresent(MailAddress.self, forKey: .resentBy))
        }
    }
}

/// An attachment's bytes, as `mail.attachment` gives them (inline, or read through a download).
public struct MailAttachmentData: Sendable, Equatable {
    public var name: String
    public var type: String
    public var data: Data
    /// A picture's Content-ID in the text of the message it is written with again (a draft's own
    /// picture, as `mail.compose` listed it); nil for a file.
    public var contentID: String?

    public init(name: String, type: String, data: Data, contentID: String? = nil) {
        self.name = name
        self.type = type
        self.data = data
        self.contentID = contentID
    }
}

private struct ReadMessages: Decodable, Sendable {
    let messages: [MailMessage]
}

private struct AttachmentAnswer: Decodable, Sendable {
    let name: String?
    let type: String?
    let size: Int?
    let data: String?
    let download: String?
}

private struct Piece: Decodable, Sendable {
    let data: String?
    let offset: Int?
    let size: Int?
}

private struct Moved: Decodable, Sendable {
    let moved: Int
}

extension EngineClient {
    /// The most bytes of one attachment read (protocol.md, Transfers).
    static let attachmentLimit = 25 << 20

    /// A message whole, its body fetched first when it is not held (`mail.read`); reading leaves
    /// it unread. `held` is given the message as the engine holds it, with no body, when the body
    /// is not held and is on its way.
    public func read(
        _ id: String, held: (@Sendable (MailMessage) -> Void)? = nil
    ) async throws(ClientError) -> MailMessage {
        var told: (@Sendable (EngineEvent) -> Void)?
        if let held {
            told = { event in
                guard event.type == "progress", let first = event.payload?.decode(ReadMessages.self)?.messages.first
                else { return }
                held(first)
            }
        }
        let read = try await call("mail.read", ["id": id], as: ReadMessages.self, progress: told)
        guard let message = read.value.messages.first else {
            throw .malformed
        }
        return message
    }

    /// A message attached to another, read as a message (`mail.attached`): `message` is the
    /// message's id (or an attached message's), `index` the attachment's number; the answer's id
    /// stands for the attached message, for its own attachments.
    public func attached(_ message: String, index: Int) async throws(ClientError) -> MailMessage {
        guard let attached = try await call(
            "mail.attached", ["id": message, "index": String(index)], as: ReadMessages.self
        ).value.messages.first else {
            throw .malformed
        }
        return attached
    }

    /// An attachment's bytes: inline in the answer, or read piece by piece through its download.
    public func attachment(_ message: String, index: Int) async throws(ClientError) -> MailAttachmentData {
        let answer = try await call(
            "mail.attachment", ["id": message, "index": String(index)], as: AttachmentAnswer.self
        ).value
        let name = answer.name ?? ""
        let type = answer.type ?? ""
        guard let download = answer.download, !download.isEmpty else {
            guard let data = Data(base64Encoded: answer.data ?? "") else { throw .malformed }
            return MailAttachmentData(name: name, type: type, data: data)
        }
        let size = min(max(answer.size ?? 0, 0), Self.attachmentLimit)
        var data = Data()
        // Each piece moves the offset on; a download that stops moving or outgrows its size ends.
        for _ in 0..<(Self.attachmentLimit / 1024) {
            let piece = try await call(
                "transfer.download", ["download": download, "offset": String(data.count)], as: Piece.self
            ).value
            guard let bytes = Data(base64Encoded: piece.data ?? "") else { throw .malformed }
            data.append(bytes)
            let total = min(max(piece.size ?? size, 0), Self.attachmentLimit)
            if bytes.isEmpty || data.count >= total { break }
        }
        guard data.count <= Self.attachmentLimit else { throw .malformed }
        return MailAttachmentData(name: name, type: type, data: data)
    }

    /// Sorts the sender of a message into Focused or Other from now on, with their mail already
    /// here (`mail.focus`); how many messages it moved.
    @discardableResult
    public func focus(sender message: String, to focus: MailFocus) async throws(ClientError) -> Int {
        try await call("mail.focus", ["message": message, "to": focus.rawValue], as: Moved.self).value.moved
    }

    /// Sorts a sender, by address, into Focused or Other from now on, with their mail already here
    /// (`mail.focus`); how many messages it moved.
    @discardableResult
    public func focus(senderAddress address: String, to focus: MailFocus) async throws(ClientError) -> Int {
        try await call("mail.focus", ["sender": address, "to": focus.rawValue], as: Moved.self).value.moved
    }
}
