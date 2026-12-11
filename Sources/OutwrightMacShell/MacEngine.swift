// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Darwin
public import Foundation
import OutwrightClient
public import OutwrightUI

/// The Mac's engine: the daemon on this computer, reached on its socket and started when none
/// answers. The daemon is the helper in the app's bundle (`Contents/Helpers/outwrightd`), started as
/// the command line starts it, in a session of its own so it outlives the app.
public enum MacEngine {
    /// Whether this build takes `OUTWRIGHT_HOME`, `OUTWRIGHT_DAEMON` and `OUTWRIGHT_COMMAND_LINK`
    /// from its environment: only a development build (`OutwrightDevelopmentOverrides` YES in its
    /// Info.plist), never a shipped one.
    public static var overrides: Bool {
        DaemonLaunch.overrides(build: BuildSettings.main.value("OutwrightDevelopmentOverrides"))
    }

    /// The daemon's home as the daemon takes it.
    public static func home(environment: [String: String], applicationSupport: URL, overrides: Bool) -> URL {
        DaemonLaunch.home(environment: environment, applicationSupport: applicationSupport, overrides: overrides)
    }

    /// Starts `model` on the daemon, then shows the Dock icon's unread number, counted again after
    /// each mail broadcast.
    @MainActor
    public static func start(_ model: AppModel) async {
        await model.startEngine()
        model.showBadge()
    }

    /// This app's daemon's home; nil when the user has no Application Support.
    public static func home() -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return home(environment: ProcessInfo.processInfo.environment, applicationSupport: support, overrides: overrides)
    }

    /// The daemon of `home`, launched from `bundle`'s helper (a development build's from
    /// `OUTWRIGHT_DAEMON` when it has none) when none answers; a daemon launched is given `patience`
    /// to answer.
    public static func lifecycle(
        home: URL, bundle: URL, environment: [String: String], overrides: Bool, patience: Duration = .seconds(10)
    ) -> DaemonLifecycle {
        DaemonLifecycle(home: home, start: { () async throws(EngineHostFailure) in
            try launch(home: home, bundle: bundle, environment: environment, overrides: overrides)
        }, patience: patience)
    }

    /// This app's daemon of `home`.
    public static func lifecycle(home: URL) -> DaemonLifecycle {
        lifecycle(
            home: home, bundle: Bundle.main.bundleURL, environment: ProcessInfo.processInfo.environment,
            overrides: overrides)
    }

    /// Launches the daemon of `home` from `bundle`, detached; returns once it is launched, not once
    /// it answers.
    static func launch(
        home: URL, bundle: URL, environment: [String: String], overrides: Bool
    ) throws(EngineHostFailure) {
        let helpers = bundle.appending(path: "Contents/Helpers", directoryHint: .isDirectory)
        guard let launch = DaemonLaunch.make(
            home: home, helpers: helpers, environment: environment, overrides: overrides,
            runnable: { FileManager.default.isExecutableFile(atPath: $0.path) })
        else { throw EngineHostFailure(reason: "no daemon to start: the app has no helper") }
        try Detached.start(launch)
    }
}

/// A process started in a session of its own (`setsid`), with nothing open but /dev/null, so it
/// lives on when the app quits; reaped once it ends, as the command line's start reaps it.
private enum Detached {
    static func start(_ launch: DaemonLaunch) throws(EngineHostFailure) {
        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes), "no spawn attributes for the daemon")
        defer { posix_spawnattr_destroy(&attributes) }
        // Default signal handling and an empty mask, whatever the app has set, and no descriptor
        // of the app's but those below.
        var everySignal = sigset_t()
        var noSignal = sigset_t()
        try check(sigfillset(&everySignal), "no signal set for the daemon")
        try check(sigemptyset(&noSignal), "no signal set for the daemon")
        try check(posix_spawnattr_setsigdefault(&attributes, &everySignal), "cannot reset the daemon's signals")
        try check(posix_spawnattr_setsigmask(&attributes, &noSignal), "cannot clear the daemon's signal mask")
        let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        try check(posix_spawnattr_setflags(&attributes, Int16(truncatingIfNeeded: flags)), "cannot detach the daemon")
        var files: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&files), "no file actions for the daemon")
        defer { posix_spawn_file_actions_destroy(&files) }
        for (descriptor, mode) in [(STDIN_FILENO, O_RDONLY), (STDOUT_FILENO, O_WRONLY), (STDERR_FILENO, O_WRONLY)] {
            try check(posix_spawn_file_actions_addopen(&files, descriptor, "/dev/null", mode, 0),
                "cannot give the daemon /dev/null")
        }
        let path = launch.executable.path
        var strings = CStrings()
        defer { strings.free() }
        let arguments = try strings.list([path])
        let environment = try strings.list(launch.environment.map { "\($0.key)=\($0.value)" })
        var pid: pid_t = 0
        try check(posix_spawn(&pid, path, &files, &attributes, arguments, environment), "starting the daemon")
        // A daemon that finds another already serving exits at once; reap it either way.
        let started = pid
        Thread.detachNewThread {
            var ended: Int32 = 0
            _ = waitpid(started, &ended, 0)
        }
    }

    /// A call's status: 0 is done; anything else ends the start with `what` and the system's reason.
    /// (`sigfillset` and `sigemptyset` answer -1 with errno, the posix_spawn calls the error itself.)
    private static func check(_ status: Int32, _ what: String) throws(EngineHostFailure) {
        guard status != 0 else { return }
        let code = status == -1 ? errno : status
        throw EngineHostFailure(reason: "\(what): \(String(cString: strerror(code)))")
    }
}

/// C strings made for a spawn, freed together however the spawn ends.
private struct CStrings {
    private var made: [UnsafeMutablePointer<CChar>] = []

    /// `strings` as a NULL-terminated list; a copy the system cannot make ends the start.
    mutating func list(_ strings: [String]) throws(EngineHostFailure) -> [UnsafeMutablePointer<CChar>?] {
        var list: [UnsafeMutablePointer<CChar>?] = []
        for string in strings {
            guard let copy = strdup(string) else { throw EngineHostFailure(reason: "no memory to start the daemon") }
            made.append(copy)
            list.append(copy)
        }
        return list + [nil]
    }

    func free() {
        for string in made { Darwin.free(string) }
    }
}
