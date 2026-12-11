// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// Which daemon the Mac app starts when none answers, and how: the helper in its bundle (a
/// development run, which has none, the one `OUTWRIGHT_DAEMON` names), told its home as the command
/// line tells it (`engine/client`'s start: `OUTWRIGHT_HOME` in the environment, no arguments).
/// `OUTWRIGHT_HOME` and `OUTWRIGHT_DAEMON` are taken from the app's environment only in a build that
/// says so (`OutwrightDevelopmentOverrides`): a shipped app never runs a program, or reaches a home,
/// its environment names.
public struct DaemonLaunch: Sendable, Equatable {
    /// The daemon to run.
    public let executable: URL
    /// The environment it runs with.
    public let environment: [String: String]

    /// The daemon's home as the daemon takes it (`protocol.DefaultHome`): `Outwright` in the user's
    /// Application Support, or `OUTWRIGHT_HOME` when set and `overrides` allows it.
    public static func home(environment: [String: String], applicationSupport: URL, overrides: Bool) -> URL {
        if overrides, let home = environment["OUTWRIGHT_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        return applicationSupport.appending(path: "Outwright", directoryHint: .isDirectory)
    }

    /// The launch for `home`: `outwrightd` in `helpers` (the bundle's `Contents/Helpers`) when it can
    /// run, else (where `overrides` allows it) the one `OUTWRIGHT_DAEMON` names when that can; nil
    /// when there is neither.
    /// `environment` is the app's, which the daemon inherits.
    public static func make(
        home: URL, helpers: URL?, environment: [String: String], overrides: Bool, runnable: (URL) -> Bool
    ) -> DaemonLaunch? {
        var candidates: [URL] = []
        if let helpers { candidates.append(helpers.appending(path: "outwrightd")) }
        if overrides, let given = environment["OUTWRIGHT_DAEMON"], !given.isEmpty {
            candidates.append(URL(fileURLWithPath: given))
        }
        guard let executable = candidates.first(where: runnable) else { return nil }
        var inherited = environment
        inherited["OUTWRIGHT_HOME"] = home.path
        return DaemonLaunch(executable: executable, environment: inherited)
    }

    /// Whether the build takes the overrides: its `OutwrightDevelopmentOverrides` is YES (a development
    /// build); anything else, or none, is a shipped build.
    public static func overrides(build: String?) -> Bool { build == "YES" }
}
