// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Observation
import OutwrightClient

/// The sync settings Settings shows (L142): how far back mail is kept in step, and what is
/// downloaded ahead of being opened. They are the engine's own settings, each account's own on this
/// device (`<key>.<account id>`) but for the space for downloaded mail, the device's; their values
/// and choices are the engine's registry, read and written through the client.
@MainActor @Observable
final class MailSyncSettings {
    /// The settings shown, by the engine's key.
    enum Key: String, CaseIterable, Sendable {
        case window = "sync_window_days"
        case fetchAhead = "fetch_ahead"
        case onMobileData = "fetch_ahead_metered"
        case largestMessage = "fetch_ahead_message_mb"
        case space = "fetch_ahead_total_mb"

        /// Whether the engine keeps it per account; the space for downloaded mail is the device's.
        fileprivate var isPerAccount: Bool { self != .space }

        /// What a select's values count: days for the window, megabytes for the sizes.
        fileprivate var countsDays: Bool { self == .window }
    }

    /// An amount as it is shown: whole years or gigabytes where it comes to them.
    enum Amount: Hashable, Sendable {
        case days(Int)
        case years(Int)
        case megabytes(Int)
        case gigabytes(Int)
    }

    struct Choice: Hashable, Identifiable, Sendable {
        /// The engine's value.
        var value: String
        var amount: Amount
        var id: String { value }
    }

    /// A select setting: its value and the engine's choices.
    struct Select: Equatable, Sendable {
        var value: String
        var choices: [Choice]
    }

    @ObservationIgnored private let app: AppModel
    /// The values shown, by key: what the engine holds, or a change on its way to it.
    private var fields: [Key: JSONValue] = [:]
    /// The values the engine holds, as it last gave them (read, or answered to a change).
    private var held: [Key: JSONValue] = [:]
    private var choices: [Key: [Choice]] = [:]
    /// Each key's latest change, counted, so an answer to an earlier one is not shown over it.
    @ObservationIgnored private var changes: [Key: Int] = [:]
    /// The changes of each key still on their way to the engine.
    @ObservationIgnored private var inFlight: [Key: Int] = [:]
    /// The settings whose latest change was not taken: the engine refused it or could not be asked.
    private var failed: Set<Key> = []
    /// The settings could not be read from the engine.
    private(set) var readFailed = false

    /// The account whose settings these are; nil for the device's (the space for downloaded mail).
    @ObservationIgnored private let account: String?

    init(app: AppModel, account: String? = nil) {
        self.app = app
        self.account = account
    }

    /// The key as the engine has it: an account's own setting names the account.
    private func engineKey(_ key: Key) -> String {
        guard key.isPerAccount, let account else { return key.rawValue }
        return "\(key.rawValue).\(account)"
    }

    /// Whether the key's latest change was not saved.
    func notSaved(_ key: Key) -> Bool {
        failed.contains(key)
    }

    /// The toggle's value; nil until the engine has given it.
    func toggle(_ key: Key) -> Bool? {
        fields[key]?.bool
    }

    /// The select's value and choices; nil until the engine has given them. A value the engine
    /// holds outside its choices (kept by an earlier version) is shown among them, in its place.
    func select(_ key: Key) -> Select? {
        guard let value = fields[key]?.string, var offered = choices[key], !offered.isEmpty else { return nil }
        if !offered.contains(where: { $0.value == value }), let own = Self.choice(value, of: key) {
            offered.append(own)
            offered.sort { (Int($0.value) ?? 0) < (Int($1.value) ?? 0) }
        }
        return Select(value: value, choices: offered)
    }

    /// Reads the settings from the engine; a setting with a change on its way keeps showing that.
    func load() async {
        let read = await app.onEngineResult { client throws(ClientError) in try await client.settingsSnapshot() }
        guard case .success(let snapshot) = read else {
            if case .failure = read { readFailed = true }
            return
        }
        readFailed = false
        for key in Key.allCases {
            let wanted = engineKey(key)
            guard let field = snapshot.fields.first(where: { $0.key == wanted }) else { continue }
            held[key] = field.value
            if inFlight[key, default: 0] == 0 { fields[key] = field.value }
            choices[key] = field.choices.compactMap { Self.choice($0.value, of: key) }
        }
    }

    /// Turns a toggle on or off.
    func set(_ key: Key, to isOn: Bool) async {
        await change(key, to: .bool(isOn)) { client, engineKey throws(ClientError) in
            try await client.setSetting(engineKey, to: isOn)
        }
    }

    /// Chooses one of a select's values.
    func set(_ key: Key, to value: String) async {
        await change(key, to: .string(value)) { client, engineKey throws(ClientError) in
            try await client.setSetting(engineKey, to: value)
        }
    }

    /// Shows the change at once and keeps the value the engine answers. On a refusal, or with no
    /// engine to ask, the value the engine holds is shown again with a word that it was not saved.
    /// An answer to a change made before the latest one is kept as held, never shown over it.
    private func change(
        _ key: Key, to value: JSONValue,
        _ write: @Sendable (EngineClient, String) async throws(ClientError) -> JSONValue
    ) async {
        let wire = engineKey(key)
        let change = changes[key, default: 0] &+ 1
        changes[key] = change
        inFlight[key, default: 0] += 1
        fields[key] = value
        let result = await app.onEngineResult { client throws(ClientError) in try await write(client, wire) }
        inFlight[key, default: 1] -= 1
        if case .success(let answered) = result { held[key] = answered == .null ? value : answered }
        guard changes[key] == change else { return }
        fields[key] = held[key]
        if case .success = result { failed.remove(key) } else { failed.insert(key) }
    }

    /// A choice the engine offers, read as an amount; nil for a value that is not a whole number.
    static func choice(_ value: String, of key: Key) -> Choice? {
        guard let count = Int(value), count > 0 else { return nil }
        let amount: Amount
        if key.countsDays {
            amount = count.isMultiple(of: 365) ? .years(count / 365) : .days(count)
        } else {
            amount = count.isMultiple(of: 1024) ? .gigabytes(count / 1024) : .megabytes(count)
        }
        return Choice(value: value, amount: amount)
    }
}
