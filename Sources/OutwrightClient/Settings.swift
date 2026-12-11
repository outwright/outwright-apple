// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// One of a `select` setting's choices.
public struct EngineSettingChoice: Sendable, Hashable, Decodable {
    public var value: String
    public var title: String

    public init(value: String, title: String) {
        self.value = value
        self.title = title
    }
}

/// One setting of the snapshot (protocol.md, Settings control): its key (`<name>.<account id>` for
/// an account's), what shows it and its value.
public struct EngineSetting: Sendable, Equatable, Decodable {
    public var key: String
    public var title: String
    public var group: String
    /// The account the setting is of; nil for the engine's own.
    public var account: String?
    /// `toggle`, `select`, `text`, `duration`, `number`, `secret`, `keyvalue` or `list`.
    public var control: String
    public var choices: [EngineSettingChoice]
    public var value: JSONValue
    /// On a gate rule's field, when the owner's timed leave for agents ends while one runs.
    public var until: Date?

    public init(
        key: String, title: String, group: String, account: String?, control: String,
        choices: [EngineSettingChoice] = [], value: JSONValue, until: Date? = nil
    ) {
        self.key = key
        self.title = title
        self.group = group
        self.account = account
        self.control = control
        self.choices = choices
        self.value = value
        self.until = until
    }

    enum CodingKeys: String, CodingKey { case key, title, group, account, control, choices, value, until }

    public init(from decoder: any Decoder) throws {
        let field = try decoder.container(keyedBy: CodingKeys.self)
        key = try field.decode(String.self, forKey: .key)
        title = try field.decodeIfPresent(String.self, forKey: .title) ?? ""
        group = try field.decodeIfPresent(String.self, forKey: .group) ?? ""
        let account = try field.decodeIfPresent(String.self, forKey: .account) ?? ""
        self.account = account.isEmpty ? nil : account
        control = try field.decodeIfPresent(String.self, forKey: .control) ?? ""
        choices = try field.decodeIfPresent([EngineSettingChoice].self, forKey: .choices) ?? []
        value = try field.decodeIfPresent(JSONValue.self, forKey: .value) ?? .null
        until = (try field.decodeIfPresent(String.self, forKey: .until)).flatMap(Self.instant)
    }

    /// An RFC 3339 time, with fractional seconds of any length or none (Go writes up to nine);
    /// nil for anything else.
    static func instant(_ text: String) -> Date? {
        guard let dot = text.firstIndex(of: ".") else { return try? Date(text, strategy: .iso8601) }
        let digits = text[text.index(after: dot)...].prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, let fraction = Double("0." + digits),
              let whole = try? Date(String(text[..<dot]) + String(text[digits.endIndex...]), strategy: .iso8601)
        else { return nil }
        return whole.addingTimeInterval(fraction)
    }
}

/// Every setting as `settings.get` answers it: the engine's own first, then each account's, then
/// the gate's rules.
public struct EngineSettings: Sendable, Equatable, Decodable {
    public var fields: [EngineSetting]

    public init(fields: [EngineSetting]) {
        self.fields = fields
    }

    /// The value of the setting with the key; nil when the snapshot has none.
    public func value(_ key: String) -> JSONValue? {
        fields.first { $0.key == key }?.value
    }
}

extension EngineClient {
    /// Every setting now (`settings.get`).
    public func settingsSnapshot() async throws(ClientError) -> EngineSettings {
        let answer = try await settings("settings.get")
        guard let snapshot = answer["snapshot"]?.decode(EngineSettings.self) else { throw .malformed }
        return snapshot
    }

    /// One setting's value now; nil when the engine has no such key.
    public func setting(_ key: String) async throws(ClientError) -> JSONValue? {
        try await settingsSnapshot().value(key)
    }

    /// Sets a toggle (`settings.set`); answers the value it now has.
    @discardableResult
    public func setSetting(_ key: String, to value: Bool) async throws(ClientError) -> JSONValue {
        try await settings("settings.set", key: key, value: .bool(value))["value"] ?? .null
    }

    /// Sets a text or a select (`settings.set`); answers the value it now has.
    @discardableResult
    public func setSetting(_ key: String, to value: String) async throws(ClientError) -> JSONValue {
        try await settings("settings.set", key: key, value: .string(value))["value"] ?? .null
    }
}
