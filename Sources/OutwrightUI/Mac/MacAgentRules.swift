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
    @State private var model: AgentRulesModel

    init(app: AppModel) {
        self.app = app
        _model = State(initialValue: AgentRulesModel(app: app))
    }

    var body: some View {
        ForEach(app.engineAccounts) { account in
            let own = model.rules.filter { $0.account == account.id }
            if !own.isEmpty {
                Section {
                    ForEach(own) { rule in row(rule) }
                } header: {
                    Text(verbatim: account.address)
                }
            }
        }
        if model.failed {
            Text(ui: "Could not be saved").foregroundStyle(.red)
        }
        Section {
        } footer: {
            Text(ui: "Allow for 10 minutes lets agents act in that account without asking until the time is up.")
        }
        // Read again while shown, so a leave given meanwhile appears and one run out goes.
        .task {
            while !Task.isCancelled {
                await model.reload()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    @ViewBuilder private func row(_ rule: AgentRule) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let choice = Binding(get: { rule.value }, set: { value in Task { await model.change(rule, to: value) } })
            Picker(selection: choice) {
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
                    Button { Task { await model.end(rule) } } label: { Text(ui: "End now") }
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
}

/// The rules Settings shows, as the daemon has them, and the owner's changes to them.
@MainActor @Observable
final class AgentRulesModel {
    @ObservationIgnored let app: AppModel
    private(set) var rules: [AgentRule] = []
    /// The last change was not taken.
    private(set) var failed = false
    /// Changes on their way to the daemon.
    @ObservationIgnored private var changing = 0

    init(app: AppModel) {
        self.app = app
    }

    /// Reads the rules again; a read that fails keeps what is shown, and none is read while a
    /// change is on its way, which would show the rule as it was.
    func reload() async {
        guard changing == 0, let read = await app.agentRules(), changing == 0 else { return }
        rules = read
    }

    /// The choice shows at once and stays while it is saved; refused, the rule goes back to what
    /// it was.
    func change(_ rule: AgentRule, to value: String) async {
        set(rule.id, to: value)
        changing &+= 1
        failed = await !app.setAgentRule(rule, to: value)
        changing = max(0, changing - 1)
        if failed { set(rule.id, to: rule.value) }
        await reload()
    }

    func end(_ rule: AgentRule) async {
        changing &+= 1
        failed = await !app.endAgentLeave(rule)
        changing = max(0, changing - 1)
        await reload()
    }

    private func set(_ id: String, to value: String) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[index].value = value
    }
}
