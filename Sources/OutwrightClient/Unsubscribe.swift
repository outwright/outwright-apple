// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// How a message offers to leave its mailing list, as `mail.read` and `mail.unsubscribe` answer it
/// (protocol.md): one click and mail are the engine's to do; a link is a page the owner opens.
public struct MailUnsubscribe: Sendable, Equatable, Decodable {
    public typealias Kind = MailUnsubscribeKind

    public var kind: MailUnsubscribeKind
    /// The list as the message names it (the sender's words).
    public var list: String
    /// The list's key: messages with the same key are of the same list, whatever name they show.
    public var key = ""
    /// The page to open, for the link kind alone: https.
    public var link: URL?
    /// The owner left this list on this account already.
    public var done: Bool

    public init(kind: MailUnsubscribeKind, list: String, link: URL? = nil, done: Bool = false) {
        self.kind = kind
        self.list = list
        self.link = link
        self.done = done
    }

    enum CodingKeys: String, CodingKey { case kind, list, key, link, done }

    /// An unknown kind, or a link kind whose page is no https address, is an error: the field reads
    /// as none (`MailMessage`).
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard let kind = MailUnsubscribeKind(rawValue: try fields.decode(String.self, forKey: .kind)) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: fields, debugDescription: "unknown kind")
        }
        self.kind = kind
        list = try fields.decodeIfPresent(String.self, forKey: .list) ?? ""
        key = try fields.decodeIfPresent(String.self, forKey: .key) ?? ""
        done = try fields.decodeIfPresent(Bool.self, forKey: .done) ?? false
        link = try fields.decodeIfPresent(String.self, forKey: .link).flatMap(URL.init(string:))
        if kind == .link {
            guard let link, link.scheme?.lowercased() == "https", link.host() != nil else {
                throw DecodingError.dataCorruptedError(forKey: .link, in: fields, debugDescription: "no https page")
            }
        } else {
            link = nil
        }
    }
}

/// The ways a message offers to leave its list.
public enum MailUnsubscribeKind: String, Sendable, Equatable {
    case oneClick, mail, link
}

extension EngineClient {
    /// Leaves the list of a message the way it offers, by one click or by mail
    /// (`mail.unsubscribe`); the list as left.
    public func unsubscribe(message: String) async throws(ClientError) -> MailUnsubscribe {
        try await call("mail.unsubscribe", ["id": message], as: MailUnsubscribe.self).value
    }
}
