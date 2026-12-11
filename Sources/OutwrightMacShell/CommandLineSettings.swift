// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AppKit
public import OutwrightUI
public import SwiftUI

/// The Settings section for the command line and agents, added by the Mac's composition.
@MainActor
public final class CommandLineSettings: SettingsSection {
    public init() {}
    public func section() -> AnyView { AnyView(CommandLineSection(access: .bundled())) }
    public var settingsGroup: SettingsGroup { .commandLine }
}

/// The command line's switch as the setting shows it: whether it is on, and what the last change
/// came to. A change runs off the main actor; the switch stays as it was, disabled, until it answers.
@MainActor @Observable
final class CommandLineSwitch {
    @ObservationIgnored let access: CommandLineAccess
    private(set) var isOn = false
    /// The command to run in a terminal, when the owner declined the prompt.
    private(set) var command: String?
    /// Something else is at the link's path.
    private(set) var occupied = false
    private(set) var failure: String?
    /// A change is running.
    private(set) var pending = false

    init(access: CommandLineAccess) {
        self.access = access
    }

    /// The setting appeared: the switch as the link is now.
    func appeared() {
        isOn = access.links.isOn
    }

    /// Switches to `wanted`: what the last change showed goes at once, and the switch is disabled
    /// until the returned task ends.
    @discardableResult
    func change(to wanted: Bool) -> Task<Void, Never> {
        command = nil
        occupied = false
        failure = nil
        pending = true
        return Task {
            switch wanted ? await access.switchOn() : await access.switchOff() {
            case .done: break
            case .showCommand(let shown): command = shown
            case .occupied: occupied = true
            case .failed(let reason): failure = reason
            }
            isOn = access.links.isOn
            pending = false
        }
    }
}

private struct CommandLineSection: View {
    @State private var state: CommandLineSwitch
    private var access: CommandLineAccess { state.access }

    init(access: CommandLineAccess) {
        _state = State(initialValue: CommandLineSwitch(access: access))
    }

    private var wanted: Binding<Bool> { Binding(get: { state.isOn }, set: { state.change(to: $0) }) }

    var body: some View {
        Section {
            HStack {
                Toggle(isOn: wanted) { Text(mac: "Use outwright in Terminal and from AI tools") }
                    .disabled(state.pending)
                    .accessibilityIdentifier("settings.commandLine")
                if state.pending { ProgressView().controlSize(.small) }
            }
            if let command = state.command {
                VStack(alignment: .leading, spacing: 6) {
                    Text(mac: "Run this in a terminal:")
                    Text(verbatim: command).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                    } label: {
                        Text(mac: "Copy the command")
                    }
                }
            }
            if state.occupied {
                Text(mac: "Something else is at /usr/local/bin/outwright. Outwright leaves it alone.")
                    .foregroundStyle(.red)
            }
            if let failure = state.failure {
                Text("The command line could not be changed: \(failure)", bundle: .module).foregroundStyle(.red)
            }
            if access.extensionFile != nil {
                Button { access.addToClaudeDesktop() } label: { Text(mac: "Add to Claude Desktop") }
                    .accessibilityIdentifier("settings.addToClaudeDesktop")
            }
        } header: {
            Text(mac: "Command line and agents")
        } footer: {
            Text(mac: """
                Lets the outwright command and AI agents reach your mail, calendar and contacts. \
                Off until you switch it on.
                """)
        }
        .onAppear { state.appeared() }
    }
}
