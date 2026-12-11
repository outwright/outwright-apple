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

    public init(
        imap: EngineServer, smtp: EngineServer, isGuessed: Bool, calDAV: String? = nil, cardDAV: String? = nil,
        outside: [String] = [], provider: String = "standard"
    ) {
        self.provider = provider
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
    }

    enum CodingKeys: String, CodingKey {
        case imap, smtp, isGuessed = "guessed", calDAV = "caldav", cardDAV = "carddav", outside, provider
    }
}

/// A server's name for itself and its version, as it says them (`accounts.software`); untrusted
/// text, empty where it said nothing.
public struct EngineSoftware: Sendable, Hashable, Decodable {
    public var name: String
    public var version: String

    public init(name: String = "", version: String = "") {
        self.name = name
        self.version = version
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? ""
    }

    enum CodingKeys: String, CodingKey { case name, version }
}

/// What an account's servers say they run (`accounts.software`).
public struct EngineServerSoftware: Sendable, Hashable, Decodable {
    public var mail: EngineSoftware
    public var calendars: EngineSoftware
    public var contacts: EngineSoftware
    /// The engine is asking the servers after this answer, so it may be what it learned before:
    /// asking again once they have answered gives what they say now.
    public var checking: Bool

    public init(mail: EngineSoftware = EngineSoftware(), calendars: EngineSoftware = EngineSoftware(),
                contacts: EngineSoftware = EngineSoftware(), checking: Bool = false) {
        self.mail = mail
        self.calendars = calendars
        self.contacts = contacts
        self.checking = checking
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mail = try container.decodeIfPresent(EngineSoftware.self, forKey: .mail) ?? EngineSoftware()
        calendars = try container.decodeIfPresent(EngineSoftware.self, forKey: .calendars) ?? EngineSoftware()
        contacts = try container.decodeIfPresent(EngineSoftware.self, forKey: .contacts) ?? EngineSoftware()
        checking = try container.decodeIfPresent(Bool.self, forKey: .checking) ?? false
    }

    enum CodingKeys: String, CodingKey { case mail, calendars, contacts, checking }
}
