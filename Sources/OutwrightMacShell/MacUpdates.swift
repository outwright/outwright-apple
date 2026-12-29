// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
public import OutwrightClient
public import OutwrightUI

/// When the automatic check runs and what it offers.
public enum MacAutoCheck {
    static let interval: TimeInterval = 24 * 3600
    /// The defaults key of the setting (on unless the owner turns it off).
    public static let enabledKey = SettingsKeys.checkForUpdates
    static let lastCheckKey = "lastUpdateCheck"
    static let lastOfferedKey = "lastOfferedVersion"

    /// Whether the owner has the automatic check on.
    public static func isEnabled(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Whether a check is due: on, and none in the last day.
    public static func isDue(enabled: Bool, last: Date?, now: Date) -> Bool {
        guard enabled else { return false }
        guard let last else { return true }
        return now.timeIntervalSince(last) >= interval
    }

    /// Whether the release is offered: each version once.
    public static func shouldOffer(_ release: MacRelease, lastOffered: String?) -> Bool {
        lastOffered != release.version.text
    }
}

/// What the build says about updates: where its releases are, and the team whose installer it
/// takes (none in a build that installs none, as the open build).
public struct MacUpdateSettings: Equatable, Sendable {
    public var repository: String?
    public var installerTeam: String?
    /// The site's `GET /api/mac`, which the full build checks with; none in the open build.
    public var endpoint: URL?

    public init(repository: String?, installerTeam: String?, endpoint: URL? = nil) {
        self.repository = repository
        self.installerTeam = installerTeam
        self.endpoint = endpoint
    }

    /// From `OutwrightReleaseRepository` (owner/name), `OutwrightInstallerTeam` and
    /// `OutwrightUpdateEndpoint` (https).
    public init(build: BuildSettings) {
        let name: (Substring) -> Bool = { part in
            !part.isEmpty && part != "." && part != ".."
                && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
        }
        let parts = build.value("OutwrightReleaseRepository")?.split(separator: "/", omittingEmptySubsequences: false)
        repository = parts.flatMap { $0.count == 2 && $0.allSatisfy(name) ? $0.joined(separator: "/") : nil }
        endpoint = build.value("OutwrightUpdateEndpoint").flatMap(Self.endpoint)
        installerTeam = build.value("OutwrightInstallerTeam")
            .flatMap { team in team.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? team : nil }
    }
}

extension MacUpdateSettings {
    /// An https address with a host and nothing else (no query, user or fragment).
    static func endpoint(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https", let host = url.host(), !host.isEmpty else {
            return nil
        }
        guard url.query() == nil, url.user() == nil, url.fragment() == nil else { return nil }
        return url
    }
}

/// Check for Updates, Update and Uninstall Outwright, as the updates window shows them.
@Observable @MainActor
public final class MacUpdates {
    public enum Phase: Equatable, Sendable {
        case idle
        case checking
        case upToDate
        case available(MacRelease)
        case failed
        /// The release feed refused or answered nonsense, which is our fault; `told` when the fault
        /// goes to us, so the owner hears we are fixing it.
        case ourFault(told: Bool)
        case working
        /// The uninstall's question, with the choice to remove the data.
        case confirmUninstall
        /// How the last step ended, said to the owner.
        case said(String)

        var isOurFault: Bool {
            if case .ourFault = self { return true }
            return false
        }
    }

    public internal(set) var phase: Phase = .idle
    /// Remove the accounts, mail and passwords with the app; off until the owner ticks it.
    public var removeData = false
    /// Raised when the automatic check finds a version to offer: the window opens.
    public private(set) var offers = 0

    let version: String
    let settings: MacUpdateSettings
    let fetch: MacReleaseFetch
    let system: any MacSystem
    let administrator: any AdministratorRunning
    /// The daemon's home, which an uninstall with the data removes.
    let home: URL
    let installation: @MainActor () async -> MacInstallation
    let unlink: @MainActor () throws(MacUpdateError) -> String?
    /// Quits the app; true quits whatever is open (after an uninstall, the daemon gone, nothing can
    /// be kept).
    let quit: @MainActor (_ whateverIsOpen: Bool) -> Void
    /// What this Mac runs and the install's random id, which a check reports to the site.
    let running: MacRunningSystem
    let device: String
    /// Where a fault of ours is reported; nil: nowhere.
    let faults: Faults?

    public init(
        version: String, settings: MacUpdateSettings, fetch: @escaping MacReleaseFetch, system: any MacSystem,
        administrator: any AdministratorRunning, home: URL,
        installation: @escaping @MainActor () async -> MacInstallation,
        unlink: @escaping @MainActor () throws(MacUpdateError) -> String?,
        quit: @escaping @MainActor (_ whateverIsOpen: Bool) -> Void = { _ in },
        running: MacRunningSystem = .unknown, device: String = "", faults: Faults? = nil
    ) {
        self.faults = faults
        self.running = running
        self.device = device
        self.version = version
        self.settings = settings
        self.fetch = fetch
        self.system = system
        self.administrator = administrator
        self.home = home
        self.installation = installation
        self.unlink = unlink
        self.quit = quit
    }

    /// Whether this build knows where its releases are.
    public var canCheck: Bool { settings.repository != nil || settings.endpoint != nil }

    /// Whether an update or uninstall is under way: nothing else starts meanwhile.
    public var isWorking: Bool { phase == .working }
    /// After a message that follows the app's removal, OK quits.
    private var quitsOnDismiss = false

    /// The running version.
    public var currentVersion: String { version }

    public func check(trigger: MacCheckTrigger = .clicked) async {
        guard canCheck, !isWorking else { return }
        phase = .checking
        let report = MacCheckReport(appVersion: version, system: running, device: device, trigger: trigger)
        switch await MacRelease.check(current: version, settings: settings, report: report, fetch: fetch) {
        case .upToDate: phase = .upToDate
        case .available(let release): phase = .available(release)
        case .failed: phase = .failed
        case .feedFault(let detail):
            faults?.report(Fault(kind: "mac.update.feed", detail: detail))
            // Said at once; that we have been told, only once the engine says the report goes.
            phase = .ourFault(told: false)
            if await faults?.goes("mac.update.feed") == true, phase == .ourFault(told: false) {
                phase = .ourFault(told: true)
            }
        }
    }

    public func update() async {
        guard case .available(let release) = phase else { return }
        phase = .working
        let updater = MacUpdater(system: system, administrator: administrator, installerTeam: settings.installerTeam)
        switch await updater.update(to: release, installation: await installation()) {
        case .handedToTerminal:
            // Homebrew quits the app on its way; it opens the new one when done.
            phase = .idle
            quit(false)
        case .installed: phase = .idle
        case .openedReleasePage: phase = .idle
        case .refused(let reason), .failed(let reason): phase = .said(reason)
        case .cancelled: phase = .available(release)
        }
    }

    public func askToUninstall() {
        guard !isWorking else { return }
        removeData = false
        phase = .confirmUninstall
    }

    public func uninstall() async {
        guard phase == .confirmUninstall else { return }
        phase = .working
        let uninstaller = MacUninstaller(system: system, administrator: administrator, home: home, unlink: unlink)
        let app = Bundle.main.bundleURL
        switch await uninstaller.uninstall(installation: await installation(), removingData: removeData, app: app) {
        case .handedToTerminal, .removed: quit(true)
        case .removedKeepingPasswords(let reason), .removedKeepingData(let reason):
            quitsOnDismiss = true
            phase = .said(reason)
        case .cancelled: phase = .confirmUninstall
        case .failed(let reason): phase = .said(reason)
        }
    }

    public func dismiss() {
        guard !isWorking else { return }
        phase = .idle
        if quitsOnDismiss { quit(true) }
    }

    /// Checks at launch and then every hour whether a day has passed, unless the owner has turned
    /// the automatic check off; a new version is offered once.
    public func runAutomaticChecks(defaults: UserDefaults = .standard) async {
        while !Task.isCancelled {
            let last = defaults.object(forKey: MacAutoCheck.lastCheckKey) as? Date
            let enabled = MacAutoCheck.isEnabled(defaults)
            if canCheck, MacAutoCheck.isDue(enabled: enabled, last: last, now: .now), phase == .idle {
                defaults.set(Date.now, forKey: MacAutoCheck.lastCheckKey)
                await check(trigger: .automatic)
                let offered = defaults.string(forKey: MacAutoCheck.lastOfferedKey)
                if case .available(let release) = phase, MacAutoCheck.shouldOffer(release, lastOffered: offered) {
                    defaults.set(release.version.text, forKey: MacAutoCheck.lastOfferedKey)
                    offers &+= 1
                } else if case .available = phase {
                    phase = .idle
                } else if phase == .upToDate || phase == .failed || phase.isOurFault {
                    phase = .idle
                }
            }
            try? await Task.sleep(for: .seconds(3600))
        }
    }
}
