// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AppKit
import OutwrightClient
public import OutwrightUI
public import SwiftUI

/// The window Check for Updates and Uninstall Outwright show in.
public struct MacUpdateWindow: Scene {
    static let id = "updates"
    let updates: MacUpdates?

    public init(updates: MacUpdates?) {
        self.updates = updates
    }

    public var body: some Scene {
        Window(Text(mac: "Outwright"), id: Self.id) {
            if let updates {
                MacUpdateView(updates: updates, carriesExtension: CommandLineAccess.bundled().extensionFile != nil)
                    .frame(width: 420)
                    .padding(20)
            }
        }
        .windowResizability(.contentSize)
    }
}

/// Opens the updates window when the automatic check has a new version to offer.
public struct MacUpdatesOpener: ViewModifier {
    let updates: MacUpdates?
    @Environment(\.openWindow) private var openWindow

    public init(updates: MacUpdates?) {
        self.updates = updates
    }

    public func body(content: Content) -> some View {
        content.onChange(of: updates?.offers ?? 0) { old, new in
            if new != old { openWindow(id: MacUpdateWindow.id) }
        }
    }
}

struct MacUpdateView: View {
    @Bindable var updates: MacUpdates
    let carriesExtension: Bool
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
        switch updates.phase {
        case .idle:
            Text(mac: "Outwright \(updates.currentVersion)")
            buttons { Button { Task { await updates.check() } } label: { Text(mac: "Check for Updates") } }
                .disabled(!updates.canCheck)
        case .checking, .working:
            ProgressView().controlSize(.small)
        case .upToDate:
            Text(mac: "Outwright is up to date.")
            buttons { okButton }
        case .available(let release):
            Text(mac: "Outwright \(release.version.text) is available. You have \(updates.currentVersion).")
            buttons {
                Button { close() } label: { Text(mac: "Later") }
                Button { Task { await updates.update() } } label: { Text(mac: "Update") }
                    .keyboardShortcut(.defaultAction)
            }
        case .failed:
            Text(mac: "Couldn't check for updates. Check your connection and try again.")
            buttons {
                Button { close() } label: { Text(mac: "Cancel") }
                Button { Task { await updates.check() } } label: { Text(mac: "Try Again") }
                    .keyboardShortcut(.defaultAction)
            }
        case .ourFault(told: true):
            Text(mac: "Couldn't check for updates because of a fault on our side. We've been told and are fixing it.")
            buttons { okButton }
        case .ourFault(told: false):
            Text(mac: "Couldn't check for updates because of a fault on our side. Try again later.")
            buttons { okButton }
        case .confirmUninstall:
            Text(mac: "Uninstall Outwright?").font(.headline)
            Toggle(isOn: $updates.removeData) { Text(mac: "Also remove my accounts, mail and passwords") }
            if carriesExtension {
                Text(mac: "Remove Outwright's extension in Claude Desktop yourself: Settings › Extensions.")
                    .foregroundStyle(.secondary)
            }
            buttons {
                Button { close() } label: { Text(mac: "Cancel") }
                    .keyboardShortcut(.cancelAction)
                Button(role: .destructive) { Task { await updates.uninstall() } } label: { Text(mac: "Uninstall") }
            }
        case .said(let text):
            Text(verbatim: text)
            buttons { okButton }
        }
    }

    private var okButton: some View {
        Button { close() } label: { Text(mac: "OK") }.keyboardShortcut(.defaultAction)
    }

    private func close() {
        updates.dismiss()
        dismissWindow(id: MacUpdateWindow.id)
    }

    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            Spacer()
            content()
        }
    }
}

extension MacUpdates {
    /// The running app's: its build settings, this Mac, the daemon of its home and the app's own
    /// connection for removing the passwords; nil without a home.
    public static func live(app: AppModel) -> MacUpdates? {
        guard let home = MacEngine.home() else { return nil }
        let bundle = Bundle.main.bundleURL
        let forget: @Sendable () async throws(MacUpdateError) -> Void = { () throws(MacUpdateError) in
            let client = await MainActor.run { app.client }
            do {
                // The owner said yes in the uninstall window, on the app's own connection, which the
                // daemon asks nothing more.
                _ = try await client.run(CommandRequest(command: "accounts.forget"), chosen: true)
            } catch {
                throw .failed(String(localized: "Outwright was removed, but its passwords were not.", bundle: .module))
            }
        }
        let system = LiveMacSystem(
            bundle: bundle, home: home, daemon: app.daemon, reconnect: { app.sceneChanged(toActive: true) },
            forget: forget)
        return MacUpdates(
            version: EngineBuild.version, settings: MacUpdateSettings(build: .main), fetch: MacRelease.liveFetch,
            system: system, administrator: OsascriptAdministrator(), home: home,
            installation: {
                await MacInstallation.detect(appPath: bundle.path, version: EngineBuild.version, probe: .live)
            },
            unlink: { () throws(MacUpdateError) -> String? in
                do throws(CommandLineError) {
                    try CommandLineAccess.bundled().links.switchOff()
                    return nil
                } catch {
                    switch error {
                    case .notPermitted(let command): return command
                    // Something that is not our link is left alone.
                    case .notOurs: return nil
                    case .failed(let reason):
                        throw .failed(
                            String(localized: "The command line could not be changed: \(reason)", bundle: .module))
                    }
                }
            },
            quit: { MacAppDelegate.quit(whateverIsOpen: $0) }, running: .live, device: InstallID.current(),
            faults: app.modules.faults)
    }
}
