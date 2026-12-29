// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes

/// The settings control: `settings.get`, `settings.set` and `settings.reset`, with the gate's rules
/// and the mail-kept settings the daemon registers.
extension FakeAccounts {
    /// The gate's rules of every account, as the daemon lists them after the settings: send with
    /// drafts among its choices, delete without; ask unless set.
    private var gateFields: [JSONValue] {
        list.flatMap { account in
            ["send", "delete"].map { kind -> JSONValue in
                let key = "gate.\(account.id).\(kind)"
                let values = kind == "send" ? ["ask", "always", "drafts", "never"] : ["ask", "always", "never"]
                var field: [String: JSONValue] = [
                    "key": .string(key), "title": .string("Agents may \(kind)"), "group": .string("Agents"),
                    "account": .string(account.id), "control": .string("select"),
                    "choices": .array(values.map { .object(["value": .string($0), "title": .string($0)]) }),
                    "value": settings[key] ?? .string("ask")
                ]
                if let until = gateUntil[key] { field["until"] = .string(until) }
                return .object(field)
            }
        }
    }

    /// The engine's settings of what mail is kept here, as the daemon registers them: the sync
    /// window and fetching ahead, each with its default and, for a select, its choices.
    static let mailKept: [MailKept] = [
        MailKept(
            key: "sync_window_days", choices: ["7", "14", "30", "60", "90", "180", "365", "730", "1825", "3650"],
            value: .string("90")),
        MailKept(key: "fetch_ahead", choices: [], value: .bool(true)),
        MailKept(key: "fetch_ahead_metered", choices: [], value: .bool(true)),
        MailKept(key: "fetch_ahead_message_mb", choices: ["1", "2", "5", "10", "25", "50", "64"], value: .string("10")),
        MailKept(
            key: "fetch_ahead_total_mb", choices: ["256", "512", "1024", "2048", "5120", "10240", "20480", "51200"],
            value: .string("2048"))
    ]

    /// One mail-kept setting: its key, its choices (none for a toggle) and its default. All but the
    /// space for downloaded mail are kept per account (`<key>.<account id>`), an account with no value
    /// of its own reading the device's (`<key>`), then the default.
    struct MailKept: Sendable {
        let key: String
        let choices: [String]
        let value: JSONValue
        var perAccount: Bool { key != "fetch_ahead_total_mb" }
    }

    /// The mail-kept settings' fields, as the snapshot lists them among the engine's own: the device's
    /// one, and one per account for the rest.
    private var mailKeptFields: [JSONValue] {
        Self.mailKept.flatMap { kept -> [JSONValue] in
            func field(_ key: String, _ account: String?) -> JSONValue {
                var field: [String: JSONValue] = [
                    "key": .string(key), "title": .string(key), "group": .string(account == nil ? "Mail" : "Accounts"),
                    "control": .string(kept.choices.isEmpty ? "toggle" : "select"),
                    "choices": .array(kept.choices.map { .object(["value": .string($0), "title": .string($0)]) }),
                    "value": settings[key] ?? settings[kept.key] ?? kept.value
                ]
                if let account { field["account"] = .string(account) }
                return .object(field)
            }
            return kept.perAccount ? list.map { field("\(kept.key).\($0.id)", $0.id) } : [field(kept.key, nil)]
        }
    }

    /// Why the daemon does not take the value for a mail-kept setting; nil when it does.
    private func mailKeptInvalid(_ key: String, _ value: JSONValue) -> String? {
        let owner = Self.mailKept.first { key == $0.key || key.hasPrefix($0.key + ".") }
        guard let kept = owner else { return nil }
        if kept.choices.isEmpty { return value.bool == nil ? "the value is a bool" : nil }
        return kept.choices.contains(value.string ?? "") ? nil : "the value is not among the choices"
    }

    /// The answer to a settings control request (`settings.get`, `settings.set`, `settings.reset`).
    mutating func settingsAnswer(_ request: JSONValue) -> JSONValue {
        switch request["operation"]?.string {
        case "settings.set":
            let key = request["key"]?.string ?? ""
            log.append("set \(key)")
            if let code = refusedSettings[key] { return ScriptedEngine.settingsRefusal(code) }
            let value = request["value"] ?? .null
            if let reason = mailKeptInvalid(key, value) { return ScriptedEngine.settingsInvalid(reason) }
            settings[key] = value
            gateUntil[key] = nil
            return .object(["value": value])
        case "settings.reset":
            let key = request["key"]?.string ?? ""
            settings[key] = nil
            return .object(["value": .null])
        default:
            let kept = Set(Self.mailKept.map(\.key))
            let keys = settings.keys.filter { key in
                let perAccountKept = Self.mailKept.contains { key.hasPrefix($0.key + ".") }
                return !key.hasPrefix("gate.") && !kept.contains(key) && !perAccountKept
            }.sorted()
            let fields = keys.map { key -> JSONValue in
                let account = list.first { key.hasSuffix(".\($0.id)") }?.id
                var field: [String: JSONValue] = [
                    "key": .string(key), "title": .string(key),
                    "group": .string(account == nil ? "General" : "Accounts"),
                    "control": .string(settings[key]?.bool == nil ? "text" : "toggle"), "choices": .array([]),
                    "value": settings[key] ?? .null
                ]
                if let account { field["account"] = .string(account) }
                return .object(field)
            }
            return .object(["snapshot": .object(["fields": .array(mailKeptFields + fields + gateFields)])])
        }
    }
}
