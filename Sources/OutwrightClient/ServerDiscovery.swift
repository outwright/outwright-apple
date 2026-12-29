// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// The servers `accounts.discover` found for an address: those its domain names, else the usual
/// names as a guess.
public struct EngineDiscovery: Sendable, Hashable, Decodable {
    public var imap: EngineServer
    public var smtp: EngineServer
    /// No record named the servers: they are the usual names for the domain.
    public var isGuessed: Bool
    /// The calendars' and contacts' addresses found (RFC 6764); untrusted text.
    public var calDAV: String?
    public var cardDAV: String?
    /// The hosts of what was found outside the address's domain; untrusted text.
    public var outside: [String]
    /// Whose the address is: a provider whose servers the engine knows (`gmail`), else the standard
    /// one (`standard`).
    public var provider: String
    /// The servers offer a sign-in by OAuth this build can use: the account signs in in the
    /// browser (`accounts.signin` with `standard`), with no password.
    public var oauth: Bool

    public init(
        imap: EngineServer, smtp: EngineServer, isGuessed: Bool, calDAV: String? = nil, cardDAV: String? = nil,
        outside: [String] = [], provider: String = "standard", oauth: Bool = false
    ) {
        self.provider = provider
        self.oauth = oauth
        self.imap = imap
        self.smtp = smtp
        self.isGuessed = isGuessed
        self.calDAV = calDAV
        self.cardDAV = cardDAV
        self.outside = outside
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        imap = try container.decode(EngineServer.self, forKey: .imap)
        smtp = try container.decode(EngineServer.self, forKey: .smtp)
        isGuessed = try container.decodeIfPresent(Bool.self, forKey: .isGuessed) ?? false
        calDAV = try container.decodeIfPresent(String.self, forKey: .calDAV)
        cardDAV = try container.decodeIfPresent(String.self, forKey: .cardDAV)
        outside = try container.decodeIfPresent([String].self, forKey: .outside) ?? []
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? "standard"
        oauth = try container.decodeIfPresent(Bool.self, forKey: .oauth) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case imap, smtp, isGuessed = "guessed", calDAV = "caldav", cardDAV = "carddav", outside, provider, oauth
    }
}
