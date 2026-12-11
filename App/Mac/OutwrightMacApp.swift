// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightMacShell
import OutwrightUI
import SwiftUI

/// Outwright on the Mac: a client of the daemon, which keeps the accounts, the mail and the
/// secrets, and runs on when the app quits.
@main
struct OutwrightMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var app: AppModel?
    @State private var updates: MacUpdates?

    init() {
        let app = Self.makeModel()
        let updates = app.flatMap { MacUpdates.live(app: $0) }
        _app = State(initialValue: app)
        _updates = State(initialValue: updates)
        // The daily check, while the owner has it on, for as long as the app runs.
        Task { await updates?.runAutomaticChecks() }
    }

    var body: some Scene {
        // One main window: the statistics question is put in one window only; compose and message
        // windows (MacWindows) stay WindowGroups.
        Window("Outwright", id: "main") {
            if let app {
                // The Mac's own window: the sidebar, the list and the reading pane, with calendar and
                // contacts as sections of it.
                MacRootView(app: app)
                    // A new day, or another time zone: the events are laid out again, and the reminders follow.
                    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                        .receive(on: DispatchQueue.main)) { _ in
                        Task { await app.dayChanged() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
                        .receive(on: DispatchQueue.main)) { _ in
                        Task { await app.phoneZoneChanged() }
                    }
                    // Compose and a double-clicked message open in windows of their own.
                    .modifier(MacWindowOpener(app: app))
                    .modifier(HelpMenuSearch(app: app))
                    .modifier(OwnerConfirmOpener(confirms: app.ownerConfirms))
                    // The window opens when the daily check has a new version to offer.
                    .modifier(MacUpdatesOpener(updates: updates))
            } else {
                ContentUnavailableView(
                    "Outwright can't open its mail store", systemImage: "exclamationmark.triangle",
                    description: Text("Restart the app. If it happens again, reinstall it."))
            }
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified)
        // Back to the front: a daemon that went meanwhile (stopped, or restarted) is reached again.
        // Never suspended: the daemon is not the app's.
        .onChange(of: scenePhase) { _, phase in
            guard let app, phase == .active else { return }
            app.sceneChanged(toActive: true)
        }
        .commands { MacCommands(app: app, updates: updates) }

        MacWindows(app: app)

        // Check for Updates and Uninstall Outwright.
        MacUpdateWindow(updates: updates)

        // The help topics, in a window of their own (the Help menu opens it).
        MacHelpWindow(app: app)

        // What the modules add to Help, each in a window of its own.
        MacHelpItemWindow(app: app)

        // Settings on ⌘, in a window of its own, as every Mac app has it.
        Settings {
            if let app {
                MacSettingsView(app: app)
                    .modifier(OwnerConfirmOpener(confirms: app.ownerConfirms))
            }
        }
    }

    /// The app on the daemon of the home the daemon itself takes, on the Mac's capabilities.
    @MainActor
    static func makeModel() -> AppModel? {
        guard let home = MacEngine.home() else { return nil }
        let daemon = MacEngine.lifecycle(home: home)
        // The daemon's confirms (an agent's send, delete or account change) are answered in the app.
        let confirms = OwnerConfirms()
        let client = AppModel.engineClient(DeferredConnection(daemon), name: "outwright-mac", confirms: confirms)
        let model = AppModel(client: client, host: daemon)
        model.ownerConfirms = confirms
        // The daemon announces new mail and shows reminders itself, under its own bundle: the owner
        // is asked through that bundle (`MacNotificationAsk`), and the app posts nothing.
        model.capabilities = .mac
        // The Dock's unread number on the Dock tile, which needs no notification permission.
        model.setBadge = { count in await MacDockBadge.set(count) }
        let ask = MacNotificationAsk.daemon(client: client)
        model.push.notifyPermission = { await ask.ask() }
        // No push to ask through: accounts that come with notifications on are asked about at start.
        model.push.notifyAtStart.enabled = true
        // The app's own folder, not the daemon's home: a choice recorded there would go with a reset home.
        // None when it cannot be made: then there are no statistics, never a throwaway folder.
        let appFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            .flatMap { MacAppFolder.make(applicationSupport: $0, bundleIdentifier: Bundle.main.bundleIdentifier ?? "") }
        // The modules are made after the model: they reach the engine through it (`model.engine`).
        model.modules = Composition.modules(engine: model.engine, folder: appFolder)
        model.modules.settingsSections.append(CommandLineSettings())
        MacNetworkWatch.start(model)
        Task { await MacEngine.start(model) }
        MacAppDelegate.model = model
        return model
    }
}
