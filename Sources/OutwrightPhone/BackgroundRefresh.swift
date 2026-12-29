// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient
public import OutwrightUI

/// iOS's scheduler of background app refresh (BackgroundTasks), as the app has it.
public protocol RefreshScheduling {
    /// Forgets the refresh asked for under `identifier`.
    func cancel(_ identifier: String)
    /// Asks for a refresh under `identifier`, not before `earliest`; a refusal says its cause
    /// (`PhoneLog.cause`).
    func submit(_ identifier: String, earliest: Date) throws(PlatformError)
}

/// Background app refresh: iOS wakes the app now and then to fetch new mail. The identifier is
/// listed in Info.plist's `BGTaskSchedulerPermittedIdentifiers` (App/app.yml).
public enum BackgroundRefresh {
    public static let identifier = "app.outwright.refresh"
    public static let interval: TimeInterval = 15 * 60
    /// The refresh's time: iOS gives a background refresh about 30 s.
    public static let time: TimeInterval = 25
    /// What the work's deadline keeps back of `time` for the one-shot engine's close: the Go
    /// engine's close may take a few seconds (the reminders' hand-over, the work behind the answers
    /// and the journal's flush, each bounded), and must end before iOS's time does (#301).
    public static let closeReserve: TimeInterval = 7
    /// The grace a cold background launch's engine gets to be suspended in (it may be replaying its
    /// queue), before the one-shot engine takes the home.
    public static let launchGrace = Duration.seconds(3)

    /// Whether the owner lets the app refresh in the background (Settings; on unless turned off).
    public static func isOn(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: SettingsKeys.backgroundRefresh) as? Bool ?? true
    }

    /// Asks for the next refresh 15 minutes from `now` (iOS decides when it really runs); turned
    /// off, cancels the one asked for instead. A refusal is noted in `log` (nil notes none), and
    /// reported to `faults` when it is our build's.
    @MainActor
    public static func schedule(
        on scheduler: any RefreshScheduling, defaults: UserDefaults, now: Date, log: PhoneLog? = nil,
        faults: Faults? = nil
    ) {
        guard isOn(defaults) else {
            scheduler.cancel(identifier)
            return
        }
        do throws(PlatformError) {
            try scheduler.submit(identifier, earliest: now.addingTimeInterval(interval))
        } catch {
            log?.note("refresh.submit", error.text)
            // The identifier missing from the permitted ones is our build's fault.
            if error.isBuildFault {
                faults?.report(Fault(
                    kind: "build.entitlement",
                    detail: "BGTaskScheduler refused \(identifier): not in BGTaskSchedulerPermittedIdentifiers"))
            }
        }
    }
}
