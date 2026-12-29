// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// One of an account's servers: its host, port and security (`tls`, `starttls`, or
/// `plain-loopback` for a test's server on the loopback).
public struct EngineServer: Sendable, Hashable, Decodable {
    public var host: String
    public var port: Int
    public var security: String

    public init(host: String, port: Int, security: String) {
        self.host = host
        self.port = port
        self.security = security
    }

    /// The server as `accounts.add` takes it: `host:port/security`, an IPv6 host in brackets.
    var wire: String {
        let named = host.contains(":") ? "[\(host)]" : host
        return "\(named):\(port)/\(security)"
    }
}

/// An account's calendars (CalDAV) or contacts (CardDAV) as its settings show them.
public struct DAVSide: Sendable, Hashable {
    /// The address in use; nil for none.
    public var address: String?
    /// The address found outside the account's domain, waiting for the owner's yes; nil for none.
    public var waiting: String?
    /// The side is off: nothing synced, nothing looked for.
    public var isOff: Bool
    /// The protocol the side comes over: `calDAV`/`cardDAV` or `graph`.
    public var via: String

    public init(address: String?, waiting: String?, isOff: Bool, via: String) {
        self.address = address
        self.waiting = waiting
        self.isOff = isOff
        self.via = via
    }
}

/// The side of an account `accounts.set` and `accounts.dav_confirm` change.
public enum DAVKind: String, Sendable, Hashable {
    case calendars, contacts
}

/// What an account's settings show (`accounts.get`); never a secret. The name, address, user, hosts
/// and addresses are untrusted text.
public struct EngineAccountDetails: Sendable, Hashable, Identifiable, Decodable {
    public var id: String
    /// What the account is called, the name its mail goes out under, and the owner's initials for
    /// its badge, as `EngineAccount` has them.
    public var name: String
    public var defaultName: String
    public var senderName: String
    public var initials: String
    public var address: String
    public var provider: String
    public var color: Int
    public var user: String
    /// `password` or `oauth`.
    public var auth: String
    public var imap: EngineServer
    public var smtp: EngineServer
    public var calendars: DAVSide
    public var contacts: DAVSide
    /// The protocol the account's mail comes over, as the engine decided it: `imap`, `jmap` or
    /// `graph` (empty from an engine that does not say).
    public var mailVia: String
    /// Whether the account's server offers JMAP, as it last answered, and the owner's Use JMAP (on
    /// until turned off): the engine syncs the account over JMAP where both hold.
    public var jmapOffered: Bool
    public var useJMAP: Bool
    /// The account's servers offer a sign-in on their own page covering every side it uses, or it
    /// signs in that way now: the owner may choose between it and a password.
    public var serverSignIn: Bool

    public init(
        id: String, name: String, defaultName: String = "", senderName: String = "", initials: String = "",
        address: String, provider: String, color: Int, user: String, auth: String, imap: EngineServer,
        smtp: EngineServer, calendars: DAVSide, contacts: DAVSide, mailVia: String = "", jmapOffered: Bool = false,
        useJMAP: Bool = true, serverSignIn: Bool = false
    ) {
        self.serverSignIn = serverSignIn
        self.mailVia = mailVia
        self.jmapOffered = jmapOffered
        self.useJMAP = useJMAP
        self.id = id
        self.name = name
        self.defaultName = defaultName
        self.senderName = senderName
        self.initials = initials
        self.address = address
        self.provider = provider
        self.color = color
        self.user = user
        self.auth = auth
        self.imap = imap
        self.smtp = smtp
        self.calendars = calendars
        self.contacts = contacts
    }

    /// Whether the account signs in in the browser rather than with a password.
    public var signsInWithBrowser: Bool { auth == "oauth" }

    enum CodingKeys: String, CodingKey {
        case id, name, defaultName = "default_name", senderName = "sender_name", initials, address, provider, color
        case user, auth, imap, smtp
        case calDAV = "caldav", calDAVWaiting = "caldav_waiting", calDAVOff = "caldav_off"
        case cardDAV = "carddav", cardDAVWaiting = "carddav_waiting", cardDAVOff = "carddav_off"
        case mailVia = "mail_via", calendarsVia = "calendars_via", contactsVia = "contacts_via"
        case jmapOffered = "jmap_offered", useJMAP = "use_jmap", serverSignIn = "server_sign_in"
    }

    public init(from decoder: any Decoder) throws {
        let account = try decoder.container(keyedBy: CodingKeys.self)
        let text = { (key: CodingKeys) throws -> String in try account.decodeIfPresent(String.self, forKey: key) ?? "" }
        let address = { (key: CodingKeys) throws -> String? in
            let value = try text(key)
            return value.isEmpty ? nil : value
        }
        id = try account.decode(String.self, forKey: .id)
        name = try text(.name)
        defaultName = try text(.defaultName)
        senderName = try text(.senderName)
        initials = try text(.initials)
        self.address = try text(.address)
        provider = try text(.provider)
        color = AccountColor.clamped(try account.decodeIfPresent(Int.self, forKey: .color) ?? 0)
        user = try text(.user)
        auth = try text(.auth)
        imap = try account.decode(EngineServer.self, forKey: .imap)
        smtp = try account.decode(EngineServer.self, forKey: .smtp)
        calendars = DAVSide(
            address: try address(.calDAV), waiting: try address(.calDAVWaiting),
            isOff: try account.decodeIfPresent(Bool.self, forKey: .calDAVOff) ?? false, via: try text(.calendarsVia))
        contacts = DAVSide(
            address: try address(.cardDAV), waiting: try address(.cardDAVWaiting),
            isOff: try account.decodeIfPresent(Bool.self, forKey: .cardDAVOff) ?? false, via: try text(.contactsVia))
        mailVia = try text(.mailVia)
        jmapOffered = try account.decodeIfPresent(Bool.self, forKey: .jmapOffered) ?? false
        useJMAP = try account.decodeIfPresent(Bool.self, forKey: .useJMAP) ?? true
        serverSignIn = try account.decodeIfPresent(Bool.self, forKey: .serverSignIn) ?? false
    }
}

/// A new account on the owner's own server, as `accounts.add` takes it. Servers and DAV addresses
/// left out are found from the address.
public struct AccountAddition: Sendable, Hashable {
    public var email: String
    public var password: String
    /// The name the account's mail goes out under.
    public var senderName: String
    /// The user name both servers sign in with; empty, the address.
    public var user: String
    public var imap: EngineServer?
    public var smtp: EngineServer?
    public var calDAV: String?
    public var cardDAV: String?
    /// The calendars' or contacts' side switched on; off, it is off from the start and nothing is
    /// looked for.
    public var calendars: Bool
    public var contacts: Bool
    /// The password provider the owner chose for the address (`gmail`), whose servers the engine
    /// knows; nil, the engine finds whose the address is.
    public var provider: String?
    /// Use JMAP for the account from the start; nil leaves it as the engine has it (on).
    public var useJMAP: Bool?

    public init(
        email: String, password: String, senderName: String = "", user: String = "", imap: EngineServer? = nil,
        smtp: EngineServer? = nil, calDAV: String? = nil, cardDAV: String? = nil, calendars: Bool = true,
        contacts: Bool = true, provider: String? = nil
    ) {
        self.provider = provider
        self.email = email
        self.password = password
        self.senderName = senderName
        self.user = user
        self.imap = imap
        self.smtp = smtp
        self.calDAV = calDAV
        self.cardDAV = cardDAV
        self.calendars = calendars
        self.contacts = contacts
    }

    var params: [String: String] {
        var params = ["email": email, "password": password]
        if !senderName.isEmpty { params["sender_name"] = senderName }
        if !user.isEmpty { params["user"] = user }
        if let imap { params["imap"] = imap.wire }
        if let smtp { params["smtp"] = smtp.wire }
        if let calDAV, !calDAV.isEmpty { params["caldav"] = calDAV }
        if let cardDAV, !cardDAV.isEmpty { params["carddav"] = cardDAV }
        if let provider, !provider.isEmpty { params["provider"] = provider }
        if !calendars { params["calendars"] = "no" }
        if !contacts { params["contacts"] = "no" }
        if let useJMAP { params["use_jmap"] = useJMAP ? "yes" : "no" }
        return params
    }

    /// What `accounts.signin` takes of it for a new account on the owner's own server: the
    /// servers and the sides, as `accounts.add` would have them; the password, user name and
    /// provider are the sign-in's.
    var signInParams: [String: String] {
        let kept: Set = ["imap", "smtp", "caldav", "carddav", "calendars", "contacts", "use_jmap"]
        return params.filter { kept.contains($0.key) }
    }
}

/// The servers found outside the address's domain that an add asks the owner about, as its
/// `owner_choice` reports them: the owner's yes is the add made again with `chosen`.
public struct AccountAddConsent: Sendable, Hashable {
    /// The hosts the password would go to; untrusted text.
    public var hosts: [String]

    public init(hosts: [String]) {
        self.hosts = hosts
    }

    /// The consent an `owner_choice` reports; nil for any other error.
    public init?(_ error: ClientError) {
        guard let choice = error.ownerChoice else { return nil }
        var hosts: [String] = []
        if case .array(let listed)? = choice.report?["hosts"] {
            hosts = listed.compactMap(\.string)
        }
        self.hosts = hosts
    }
}

/// The changes not on the server yet that blanking a calendars or contacts address loses, as the
/// engine's `owner_choice` for it reports them: the owner's yes is the change made again with `chosen`.
public struct DAVLoss: Sendable, Hashable {
    public var events: Int
    public var contacts: Int

    public init(events: Int = 0, contacts: Int = 0) {
        self.events = events
        self.contacts = contacts
    }

    /// The loss an `owner_choice` reports; nil for any other error.
    public init?(_ error: ClientError) {
        guard let choice = error.ownerChoice else { return nil }
        let count = { (key: String) -> Int in
            guard case .number(let number)? = choice.report?[key], number.isFinite, number >= 0, number < 1_000_000_000
            else { return 0 }
            return Int(number)
        }
        self.init(events: count("unsent_calendars"), contacts: count("unsent_contacts"))
    }
}

/// Whose an address is (`accounts.provider`), and whether it signs in in the browser.
public struct AccountProviderInfo: Sendable, Hashable, Decodable {
    public var provider: String
    public var isOAuth: Bool

    public init(provider: String, isOAuth: Bool) {
        self.provider = provider
        self.isOAuth = isOAuth
    }

    enum CodingKeys: String, CodingKey { case provider, isOAuth = "oauth" }
}

private struct Details: Decodable, Sendable {
    let account: EngineAccountDetails
}

private struct Added: Decodable, Sendable {
    let account: EngineAccount
}

extension EngineClient {
    /// What the account's settings show (`accounts.get`).
    public func accountDetails(_ id: String) async throws(ClientError) -> EngineAccountDetails {
        try await call("accounts.get", ["id": id], as: Details.self).value.account
    }

    /// Changes what is given of the account's name, sender name and initials in one call, all or none
    /// (`accounts.set`): a blank name or blank initials give it back its own.
    public func updateAccount(
        _ id: String, name: String? = nil, senderName: String? = nil, initials: String? = nil
    ) async throws(ClientError) {
        var params = ["account": id]
        if let name { params["name"] = name }
        if let senderName { params["sender_name"] = senderName }
        if let initials { params["initials"] = initials }
        _ = try await call("accounts.set", params, as: Details.self)
    }

    /// Keeps another password for the account once both its servers take it (`accounts.set`, on its
    /// own): a refusal is `sign_in_needed`, a server that fails `server_failed`, and the old one stays.
    public func changePassword(_ id: String, password: String) async throws(ClientError) {
        _ = try await call("accounts.set", ["account": id, "password": password], as: Details.self)
    }

    /// The CalDAV and CardDAV addresses the owner typed, in one change (`accounts.set`): nil is left
    /// as it is, blank is none. A blank one that loses changes not on the server yet is the owner's
    /// choice first (`DAVLoss`); `chosen` is the yes. The account as kept.
    @discardableResult
    public func setDAVAddresses(
        account: String, calDAV: String?, cardDAV: String?, chosen: Bool = false
    ) async throws(ClientError) -> EngineAccountDetails {
        var params = ["account": account]
        if let calDAV { params["caldav"] = calDAV }
        if let cardDAV { params["carddav"] = cardDAV }
        return try await call("accounts.set", params, chosen: chosen, as: Details.self).value.account
    }

    /// The owner's Use JMAP (`accounts.set`'s `use_jmap`): on, the account's mail comes over JMAP
    /// where its server offers it; off, over IMAP. The engine moves the account by itself.
    @discardableResult
    public func setUseJMAP(account: String, isOn: Bool) async throws(ClientError) -> EngineAccountDetails {
        let params = ["account": account, "use_jmap": isOn ? "yes" : "no"]
        return try await call("accounts.set", params, as: Details.self).value.account
    }

    /// The owner's yes or no to the address found outside the account's domain
    /// (`accounts.dav_confirm`).
    @discardableResult
    public func answerDAVAddress(account: String, kind: DAVKind, yes: Bool) async throws(ClientError)
        -> EngineAccountDetails {
        let params = ["account": account, "kind": kind.rawValue, "yes": yes ? "yes" : "no"]
        return try await call("accounts.dav_confirm", params, as: Details.self).value.account
    }

    /// The servers the address's domain names, else the usual names as a guess (`accounts.discover`).
    public func discoverServers(email: String) async throws(ClientError) -> EngineDiscovery {
        try await call("accounts.discover", ["email": email], as: EngineDiscovery.self).value
    }

    /// Adds an account on the owner's own server (`accounts.add`). Servers found outside the
    /// address's domain are first the owner's choice (`AccountAddConsent`); `chosen` is the yes.
    public func addAccount(_ addition: AccountAddition, chosen: Bool = false) async throws(ClientError)
        -> EngineAccount {
        try await call("accounts.add", addition.params, chosen: chosen, as: Added.self).value.account
    }

    /// Signs in to an account in the browser, new or one to sign in again (`accounts.signin`), with
    /// the provider that claims the address unless one is named. `progress` hears the job's notes
    /// (the browser is open at a host). `servers` gives a new own-server account's servers and
    /// sides, as `accounts.add` takes them.
    @discardableResult
    public func signIn(
        email: String, provider: String? = nil, servers: AccountAddition? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws(ClientError) -> EngineAccount {
        var params = servers?.signInParams ?? [:]
        params["email"] = email
        if let provider, !provider.isEmpty { params["provider"] = provider }
        let end = try await run(CommandRequest(command: "accounts.signin", params: params)) { event in
            if let note = event.note { progress?(note) }
        }
        guard let added = (end.payload ?? .object([:])).decode(Added.self) else { throw .malformed }
        return added.account
    }

    /// Whose the address is, by its domain alone, and whether it signs in in the browser
    /// (`accounts.provider`).
    public func accountProvider(email: String) async throws(ClientError) -> AccountProviderInfo {
        try await call("accounts.provider", ["email": email], as: AccountProviderInfo.self).value
    }

    /// Turns the account off on this device, or on again (`accounts.set_off`): off, it is not synced
    /// or shown here and nothing is removed; the other devices keep it.
    public func setAccountOff(_ id: String, off: Bool) async throws(ClientError) {
        _ = try await call("accounts.set_off", ["account": id, "off": off ? "yes" : "no"], as: Details.self)
    }
}
