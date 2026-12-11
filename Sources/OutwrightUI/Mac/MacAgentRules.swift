// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import SwiftUI

/// What agents may do in one account, for one kind of act: the daemon's standing rule
/// (`gate.<account>.<kind>`) and the timed leave the owner gave in a confirm, while it runs.
struct AgentRule: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case send, delete }

    /// The setting's key.
    var id: String
    var account: String
    var kind: Kind
    /// The rule: ask, always, drafts (send only) or never.
    var value: String
    var choices: [EngineSettingChoice]
    /// When the timed leave ends, nil while none runs.
    var until: Date?
}

extension AppModel {
    /// Every account's rules for agents, send then delete, from the daemon's settings; nil when the
    /// engine could not be asked.
    func agentRules() async -> [AgentRule]? {
        let fields = await onEngine { client throws(ClientError) in try await client.settingsSnapshot().fields }
        return fields?.compactMap { field -> AgentRule? in
            guard field.key.hasPrefix("gate."), let account = field.account,
                  let kind = AgentRule.Kind(rawValue: String(field.key.split(separator: ".").last ?? "")),
                  case let .string(value) = field.value
            else { return nil }
            return AgentRule(
                id: field.key, account: account, kind: kind, value: value, choices: field.choices, until: field.until)
        }
    }

    /// Sets a rule; whether the daemon took it. Setting a rule ends its timed leave.
    func setAgentRule(_ rule: AgentRule, to value: String) async -> Bool {
        let key = rule.id
        let set = await onEngineResult { client throws(ClientError) in try await client.setSetting(key, to: value) }
        if case .success = set { return true }
        return false
    }

    /// Ends a rule's timed leave now, the rule kept as the daemon has it now (read again, so a
    /// change made elsewhere since is not undone).
    func endAgentLeave(_ rule: AgentRule) async -> Bool {
        guard let now = await agentRules()?.first(where: { $0.id == rule.id }) else { return false }
        return await setAgentRule(now, to: now.value)
    }
}

/// Settings' rules for agents: per account, whether an agent's send and delete ask first, go ahead,
/// only save drafts or are never allowed, and a running timed leave with a way to end it.
struct MacAgentRulesSettings: View {
    let app: AppModel
    @State private var rules: [AgentRule] = []
    @State private var failed = false

    var body: some View {
        ForEach(app.engineAccounts) { account in
            let own = rules.filter { $0.account == account.id }
            if !own.isEmpty {
                Section {
                    ForEach(own) { rule in row(rule) }
                } header: {
                    Text(verbatim: account.address)
                }
            }
        }
        if failed {
            Text(ui: "Could not be saved").foregroundStyle(.red)
        }
        Section {
        } footer: {
            Text(ui: "Allow for 10 minutes lets agents act in that account without asking until the time is up.")
        }
        // Read again while shown, so a leave given meanwhile appears and one run out goes.
        .task {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    @ViewBuilder private func row(_ rule: AgentRule) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(selection: Binding(get: { rule.value }, set: { value in Task { await change(rule, to: value) } })) {
                ForEach(rule.choices, id: \.value) { choice in
                    Self.title(choice).tag(choice.value)
                }
            } label: {
                rule.kind == .send ? Text(ui: "Agents may send") : Text(ui: "Agents may delete")
            }
            .accessibilityIdentifier("settings.agents.\(rule.id)")
            if let until = rule.until {
                HStack {
                    Text(ui: "Allowed without asking until \(until.formatted(date: .omitted, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button { Task { await end(rule) } } label: { Text(ui: "End now") }
                        .controlSize(.small)
                }
            }
        }
    }

    private static func title(_ choice: EngineSettingChoice) -> Text {
        switch choice.value {
        case "ask": Text(ui: "Ask me first")
        case "always": Text(ui: "Go ahead without asking")
        case "drafts": Text(ui: "Only save drafts")
        case "never": Text(ui: "Never")
        default: Text(verbatim: choice.title)
        }
    }

    private func reload() async {
        if let read = await app.agentRules() { rules = read }
    }

    private func change(_ rule: AgentRule, to value: String) async {
        failed = await !app.setAgentRule(rule, to: value)
        await reload()
    }

    private func end(_ rule: AgentRule) async {
        failed = await !app.endAgentLeave(rule)
        await reload()
    }
}
