// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// An account's automatic replies (out of office) as the engine holds them (`accounts.autoreplies`):
/// the owner's setting, and what the account's server allows.
public struct AutoReplies: Sendable, Equatable, Decodable {
    public var account: String
    public var enabled: Bool
    public var message: String
    /// Microsoft work accounts: the reply to people outside the organization; "" for the same one.
    public var externalMessage: String
    /// Microsoft work accounts: `all`, `organization` or `contacts`; "" where there is no choice.
    public var audience: String
    /// The period they run in; nil for none.
    public var start: Date?
    public var end: Date?
    /// Another app's reply on the server, which Outwright leaves to that app.
    public var setElsewhere: Bool
    /// Outwright's own reply was taken out because another app set one.
    public var replacedByOther: Bool
    /// The account must sign in again before its replies can be set.
    public var needsSignIn: Bool
    public var canSchedule: Bool
    public var canAudience: Bool
    /// The server's reason for refusing the owner's last change; "" for none.
    public var refused: String
    /// How they reach the server; `none` where it keeps none, "" before the engine looked.
    public var path: String

    /// Whether the account's server keeps automatic replies, as far as the engine knows.
    public var isOffered: Bool { !path.isEmpty && path != "none" }

    public init(
        account: String, enabled: Bool = false, message: String = "", externalMessage: String = "",
        audience: String = "", start: Date? = nil, end: Date? = nil, setElsewhere: Bool = false,
        replacedByOther: Bool = false, needsSignIn: Bool = false, canSchedule: Bool = false,
        canAudience: Bool = false, refused: String = "", path: String = ""
    ) {
        self.account = account
        self.enabled = enabled
        self.message = message
        self.externalMessage = externalMessage
        self.audience = audience
        self.start = start
        self.end = end
        self.setElsewhere = setElsewhere
        self.replacedByOther = replacedByOther
        self.needsSignIn = needsSignIn
        self.canSchedule = canSchedule
        self.canAudience = canAudience
        self.refused = refused
        self.path = path
    }

    enum CodingKeys: String, CodingKey {
        case account, enabled, message, externalMessage, audience, start, end, setElsewhere, replacedByOther
        case needsSignIn, canSchedule, canAudience, refused, path
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        let flag = { (key: CodingKeys) in (try? row.decodeIfPresent(Bool.self, forKey: key)) ?? false }
        let text = { (key: CodingKeys) in (try? row.decodeIfPresent(String.self, forKey: key)) ?? "" }
        account = try row.decode(String.self, forKey: .account)
        enabled = flag(.enabled)
        message = text(.message)
        externalMessage = text(.externalMessage)
        audience = text(.audience)
        // A period's ends that cannot be read are none, together.
        let start = EngineDate.parse(text(.start))
        let end = EngineDate.parse(text(.end))
        if let start, let end, end > start {
            self.start = start
            self.end = end
        }
        setElsewhere = flag(.setElsewhere)
        replacedByOther = flag(.replacedByOther)
        needsSignIn = flag(.needsSignIn)
        canSchedule = flag(.canSchedule)
        canAudience = flag(.canAudience)
        refused = text(.refused)
        path = text(.path)
    }

    /// The owner's setting these hold.
    public var setting: AutoReplySetting {
        AutoReplySetting(
            enabled: enabled, message: message, start: start, end: end, audience: audience,
            externalMessage: externalMessage)
    }
}

/// What the owner sets (`accounts.autoreplies.set`).
public struct AutoReplySetting: Sendable, Equatable {
    public var enabled: Bool
    public var message: String
    public var start: Date?
    public var end: Date?
    public var audience: String
    public var externalMessage: String

    public init(
        enabled: Bool, message: String, start: Date? = nil, end: Date? = nil, audience: String = "",
        externalMessage: String = ""
    ) {
        self.enabled = enabled
        self.message = message
        self.start = start
        self.end = end
        self.audience = audience
        self.externalMessage = externalMessage
    }

    /// The command's params.
    var params: [String: String] {
        var out = ["enabled": enabled ? "yes" : "no", "message": message]
        if let start, let end {
            out["start"] = start.formatted(.iso8601)
            out["end"] = end.formatted(.iso8601)
        }
        if !audience.isEmpty { out["audience"] = audience }
        if !externalMessage.isEmpty { out["external_message"] = externalMessage }
        return out
    }
}

extension EngineClient {
    /// The account's automatic replies (`accounts.autoreplies`).
    public func autoReplies(account: String) async throws(ClientError) -> AutoReplies {
        try await call("accounts.autoreplies", ["account": account], as: AutoReplies.self).value
    }

    /// Sets the account's automatic replies (`accounts.autoreplies.set`); their state as kept.
    public func setAutoReplies(account: String, _ setting: AutoReplySetting) async throws(ClientError) -> AutoReplies {
        var params = setting.params
        params["account"] = account
        return try await call("accounts.autoreplies.set", params, as: AutoReplies.self).value
    }
}
