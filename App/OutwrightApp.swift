// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Combine
import Foundation
import OutwrightClient
import OutwrightHandover
import OutwrightPhone
import OutwrightUI
import SwiftUI
import UserNotifications

@main
struct OutwrightApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var app: AppModel? = Self.makeModel().map { model in
        // A test that is not about What's new keeps it off its screens.
        model.usage.whatsNewState.enabled = Self.hooks.showsWhatsNew
        return model
    }

    var body: some Scene {
        WindowGroup {
            if let app {
                RootView(app: app)
                    // App lock's cover, in a window of its own over this scene.
                    .background(LockWindowInstaller(lock: app.lock, covered: app.lock.isCovered))
                    // A new day, or another time zone: the events are laid out again, and the reminders follow.
                    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                        .receive(on: DispatchQueue.main)) { _ in
                        Task { await app.dayChanged() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
                        .receive(on: DispatchQueue.main)) { _ in
                        Task { await app.phoneZoneChanged() }
                    }
                    // The first unlock after a restart: a handover that waited for the keychain goes on.
                    .onReceive(NotificationCenter.default.publisher(
                        for: UIApplication.protectedDataDidBecomeAvailableNotification
                    ).receive(on: DispatchQueue.main)) { _ in
                        Task { await app.handover.protectedDataBecameAvailable() }
                    }
            } else {
                ContentUnavailableView(
                    "Outwright can't open its mail store", systemImage: "exclamationmark.triangle",
                    description: Text("Restart the app. If it happens again, reinstall it."))
            }
        }
        // App lock follows the app in and out of the front, in sample mode too; from the first
        // phase on, so a cold launch asks at once.
        .onChange(of: scenePhase, initial: true) { _, phase in
            app?.lock.sceneChanged(to: phase)
        }
        .onChange(of: scenePhase) { _, phase in
            guard let app, !Self.isSample else { return }
            switch phase {
            case .active:
                let change = app.sceneChanged(toActive: true)
                // The nothing-new notices of earlier pushes go when the app comes to the front.
                Task { await QuietNotices().clear() }
                // Once the engine is back: push renewed at most every 12 hours.
                Task {
                    await change.value
                    await app.push.renewPushIfDue()
                }
            case .background:
                Self.scheduleRefresh()
                Self.engineToBackground(app)
                app.setup.sweepSetupFiles()
            default:
                break
            }
        }
        .backgroundTask(.appRefresh(BackgroundRefresh.identifier)) {
            // Turned off in settings: nothing is fetched and none is asked for again.
            guard BackgroundRefresh.isOn(.standard) else { return }
            // The next one is asked for first, so a refresh cut short still leaves one coming.
            await Self.scheduleRefresh()
            await Self.refreshInBackground()
        }
    }

    /// The test hooks this build names (only the end-to-end build has any).
    @MainActor static let hooks = LaunchHookSet(named: BuildSettings.main.launchHooks)

    /// The app runs on a sample (the end-to-end build's `--sample`).
    @MainActor static var isSample: Bool { hooks.startsSample }

    /// The phone's services for the app's engine: the sign-in sheet, Bonjour while it syncs, and the
    /// build's security chip.
    nonisolated static func engineBinding(syncing: Bool) -> (any EngineBinding)? {
        EngineServices.make(browser: SignInBrowser.shared, neighbours: syncing, chip: Composition.chip(),
            deviceKey: Composition.deviceKey())
            .map(GoBinding.init)
    }

    /// The sample when a hook gives one; otherwise the app on its engine, which takes over what an
    /// upgraded phone's Swift engine kept (the handover).
    @MainActor
    static func makeModel() -> AppModel? {
        if let sample = hooks.sampleModel() {
            return sample
        }
        guard let folder = applicationSupport() else { return nil }
        // Application Support, where the modules' files stay (a fresh start clears the app group too).
        hooks.prepare(storeFolder: folder)
        // What an earlier run left, removed in the background: the first frame waits for none of it.
        LaunchCleanup.start()
        let offset = hooks.clockOffset
        let clock: @Sendable () -> Date = { [offset] in Date().addingTimeInterval(offset) }
        let settings = BuildSettings.main
        let appGroup = settings.appGroup
        // Bonjour for the app's own engine; the one-shot engine needs none.
        let engine = PhoneEngine.phone(
            build: EngineBuild.values { settings.value($0) ?? ($0 == "OutwrightVersion" ? EngineBuild.version : nil) },
            home: { () throws(EngineHostError) in try EngineHost.home(appGroup: appGroup) },
            homeRequests: appGroup.map { DarwinHomeRequests(appGroup: $0) as any HomeRequests } ?? NoHomeRequests(),
            binding: engineBinding)
        phoneEngine = engine
        let model = AppModel(client: AppModel.engineClient(DeferredConnection(engine)), host: engine)
        // The sign-in sheet closes when the engine's sign-in answers; the owner's Cancel ends it.
        model.setup.signInSheet = SignInSheetControl(close: { SignInBrowser.shared.finish() })
        SignInBrowser.shared.cancelled = { [weak model] in Task { @MainActor in model?.setup.cancelSignIn() } }
        // A phone upgraded from the Swift engine hands what it kept to the engine at its start.
        model.handover.reader = Handover(
            places: HandoverPlaces(applicationSupport: folder, container: PushPlaces.container),
            names: Self.oldKeychainNames(settings),
            parts: Composition.handoverParts(), oauthClientIDs: Composition.oauthClientIDs(),
            device: UIDevice.current.name)
        // The modules are made after the model: they reach the engine through it (`model.engine`).
        var modules = Composition.modules(engine: model.engine, folder: folder, hooks: hooks.hooks)
        modules.providers = hooks.providers(modules.providers)
        install(modules, in: model, settings: settings)
        model.now = clock
        model.push.support = AppPush.support()
        model.push.backgroundRefreshAllowed = { UIApplication.shared.backgroundRefreshStatus == .available }
        model.push.openSystemSettings = {
            if let settings = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(settings) }
        }
        // The phone's copy of the contacts, kept by the app beside its store.
        let phoneRecords = PhoneExportRecords(file: folder.appending(path: "phone-contacts.json"))
        model.phoneExport = PhoneExport(phone: SystemPhoneContacts(), records: phoneRecords)
        model.postNotices = { await NewMailPosting.post($0, log: Self.log) }
        // A test's hooks work on the engine first (the accounts it starts with), then the app reads it.
        let engineHooks = hooks.hooks.compactMap { $0 as? any EngineLaunchHooks }
        Task {
            for hook in engineHooks { await hook.engineReady(engine) }
            await model.launchOnEngine(
                token: { AppPush.deviceToken }, inBackground: { Self.inBackground() },
                // A launch's engine gets a cold launch's grace, so a refresh it was launched for keeps its time.
                toBackground: { Self.engineToBackground($0, atMost: BackgroundRefresh.launchGrace) })
        }
        NetworkWatch.start({ [weak model] in model?.networkChanged() }, path: { [weak model] expensive, constrained in
            model?.networkPath(expensive: expensive, constrained: constrained)
        })
        shared = model
        taps.front = model
        taps.openPending()
        return model
    }

    /// Where a tapped notification opens: the model in front, the sample's too.
    @MainActor static let taps = NotificationTaps()

    /// The model a background refresh works on: the app's own, never the sample's.
    @MainActor static var shared: AppModel?
    /// The app's trip to the background: its engine suspended under a background task of its own, so
    /// what runs gets the time iOS gives to end before the files are let go (`EngineGrace`), at most
    /// `atMost`.
    @MainActor static func engineToBackground(_ app: AppModel, atMost: Duration = AppModel.engineGrace) {
        EngineGrace.suspendEngine(tasks: UIKitGraceTasks()) { grace in
            let change = app.sceneChanged(toActive: false, grace: min(grace, atMost))
            return Task {
                await change.value
                return !app.engineHeldFiles
            }
        }
    }

    /// iOS has the app in the background (launched there, or gone there).
    @MainActor static func inBackground() -> Bool { UIApplication.shared.applicationState == .background }

    /// The app's engine, which background work opens the one-shot engine beside.
    @MainActor static var phoneEngine: PhoneEngine?

    /// The phone's log of failures outside the engine, in the engine's home (`PhoneLog`).
    nonisolated static let log = PhoneLog.at(appGroup: BuildSettings.main.appGroup)

    /// The keychain services the Swift engine kept its secrets under, as the build names them (none in
    /// the open build), which the handover reads.
    static func oldKeychainNames(_ settings: BuildSettings) -> OldKeychainNames {
        OldKeychainNames(
            engine: settings.value("OutwrightOldKeychainService"),
            push: settings.value("OutwrightOldPushKeychainService"))
    }

    /// Gives the model its modules, and reports a fault of our build in the app group's container to
    /// their faults.
    @MainActor
    private static func install(_ modules: Modules, in model: AppModel, settings: BuildSettings) {
        model.modules = modules
        let faults = modules.faults
        appFaults = faults
        model.push.buildNamesRelay = settings.relay != nil
        PushPlaces.reportMissing(
            appGroup: settings.appGroup,
            lookup: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }, faults: faults)
    }

    /// The app's one `Faults`, set when the modules are installed, so a refresh refused for our build
    /// reports whichever way the app was launched.
    @MainActor private static var appFaults: Faults?

    /// Asks for the next background refresh (`BackgroundRefresh`).
    @MainActor
    static func scheduleRefresh() {
        BackgroundRefresh.schedule(
            on: SystemRefreshScheduler(), defaults: .standard, now: Date(), log: Self.log,
            faults: appFaults)
    }

    /// The app's background work (a refresh, the relay's wake) on its own model and engine, never
    /// the sample's; nil before they are made.
    @MainActor
    static func background() -> PhoneBackground? {
        guard let app = shared, let engine = phoneEngine else { return nil }
        return PhoneBackground(
            app: app, oneShot: { await engine.oneShot() },
            inBackground: { Self.inBackground() },
            post: { await NewMailPosting.post($0, log: Self.log) }, log: Self.log, tasks: { UIKitGraceTasks() })
    }

    /// A background refresh (`PhoneBackground.refresh`).
    @MainActor
    static func refreshInBackground() async {
        await background()?.refresh()
    }

    /// The relay's wake (`PhoneBackground.renewPushOnWake`): whether push was renewed.
    @MainActor
    static func renewPushOnWake() async -> Bool {
        await background()?.renewPushOnWake() ?? false
    }

    static func applicationSupport() -> URL? {
        try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }
}
