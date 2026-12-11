// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// One sender on the list: the key it is kept and matched by, what `forgetPictures` takes, and
/// what the owner reads of it (the domain in Unicode), the key itself when the engine shows that.
public struct PictureSenderEntry: Sendable, Equatable, Decodable, Identifiable {
    public var sender: String
    public var shown: String
    public var id: String { sender }

    public init(sender: String, shown: String? = nil) {
        self.sender = sender
        self.shown = shown ?? sender
    }

    enum CodingKeys: String, CodingKey {
        case sender, shown
    }

    public init(from decoder: any Decoder) throws {
        let entry = try decoder.container(keyedBy: CodingKeys.self)
        sender = try entry.decode(String.self, forKey: .sender)
        shown = try entry.decodeIfPresent(String.self, forKey: .shown).flatMap { $0.isEmpty ? nil : $0 } ?? sender
    }
}

private struct PictureSendersAnswer: Decodable, Sendable {
    let senders: [PictureSenderEntry]
}

private struct PictureSenderAnswer: Decodable, Sendable {
    let sender: String
}

/// The senders whose pictures are always downloaded, as the engine keeps them (protocol.md,
/// `mail.allow_pictures`): addresses and domains, lowercased.
extension EngineClient {
    /// The senders and domains on the list, in order (`mail.picture_senders`).
    public func pictureSenders() async throws(ClientError) -> [PictureSenderEntry] {
        try await call("mail.picture_senders", [:], as: PictureSendersAnswer.self).value.senders
    }

    /// Always downloads the pictures of the message's sender from now on, or with `domain` of their
    /// whole domain (`mail.allow_pictures`); the sender as the list keeps it.
    @discardableResult
    public func allowPictures(fromSenderOf message: String, domain: Bool) async throws(ClientError) -> String {
        var params = ["message": message]
        if domain { params["domain"] = "yes" }
        return try await call("mail.allow_pictures", params, as: PictureSenderAnswer.self).value.sender
    }

    /// Always downloads the pictures of an address's or a domain's mail from now on.
    @discardableResult
    public func allowPictures(sender: String) async throws(ClientError) -> String {
        try await call("mail.allow_pictures", ["sender": sender], as: PictureSenderAnswer.self).value.sender
    }

    /// Takes a sender or a domain off the list (`mail.forget_pictures`).
    public func forgetPictures(_ sender: String) async throws(ClientError) {
        _ = try await call("mail.forget_pictures", ["sender": sender], as: PictureSenderAnswer.self)
    }
}
