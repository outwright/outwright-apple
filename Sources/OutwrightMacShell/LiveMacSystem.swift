// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AppKit
public import Foundation
public import OutwrightUI

/// This Mac: the app's own command line (`Contents/Helpers/outwright`) for the daemon, kept aside
/// while the daemon is held so it can still be stopped once the app is gone, Terminal through a
/// `.command` file (no Automation permission is asked), and the Finder's Bin.
public struct LiveMacSystem: MacSystem {
    /// The app's bundle, whose helper speaks to the daemon.
    let bundle: URL
    /// The daemon's home, which the helper is pointed at.
    let home: URL
    /// The app's daemon, held while it is stopped on purpose.
    let daemon: DaemonLifecycle?
    /// The app reaching its daemon again, after a step was cancelled.
    let reconnect: @MainActor @Sendable () -> Void
    /// accounts.forget, run on the app's own connection with the owner's yes.
    let forgetSecrets: @Sendable () async throws(MacUpdateError) -> Void

    public init(
        bundle: URL, home: URL, daemon: DaemonLifecycle?, reconnect: @escaping @MainActor @Sendable () -> Void,
        forget: @escaping @Sendable () async throws(MacUpdateError) -> Void
    ) {
        self.bundle = bundle
        self.home = home
        self.daemon = daemon
        self.reconnect = reconnect
        self.forgetSecrets = forget
    }

    private var bundledHelper: URL { bundle.appending(path: "Contents/Helpers/outwright") }
    /// Where the helper is kept while the daemon is held: this process's own.
    private var keptHelper: URL {
        FileManager.default.temporaryDirectory
            .appending(path: "outwright-helper-\(ProcessInfo.processInfo.processIdentifier)/outwright")
    }
    private var helper: String {
        FileManager.default.isExecutableFile(atPath: keptHelper.path) ? keptHelper.path : bundledHelper.path
    }
    private var environment: [String: String] {
        ProcessInfo.processInfo.environment.merging(["OUTWRIGHT_HOME": home.path]) { _, new in new }
    }

    public func hold() async {
        await daemon?.hold(true)
        let folder = keptHelper.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: bundledHelper, to: keptHelper)
    }

    public func release() async {
        await daemon?.hold(false)
        try? FileManager.default.removeItem(at: keptHelper.deletingLastPathComponent())
        await MainActor.run { reconnect() }
    }

    public func download(_ url: URL) async throws(MacUpdateError) -> URL {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let folder = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let reason = String(localized: "The installer could not be downloaded.", bundle: .module)
        do {
            let (file, response) = try await session.download(for: URLRequest(url: url, timeoutInterval: 600))
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                try? FileManager.default.removeItem(at: file)
                throw MacUpdateError.failed(reason)
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appending(path: url.lastPathComponent)
            try FileManager.default.moveItem(at: file, to: target)
            return target
        } catch let error as MacUpdateError {
            throw error
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw .failed(reason)
        }
    }

    public func discard(_ download: URL) async {
        try? FileManager.default.removeItem(at: download.deletingLastPathComponent())
    }

    public func installerTeam(of pkg: URL) async -> String? {
        let output = await MacProcess.run("/usr/sbin/pkgutil", ["--check-signature", pkg.path])
        return output.flatMap { MacUpdater.team(inSignature: $0) }
    }

    public func stopDaemon() async {
        guard await MacProcess.status(helper, ["daemon", "stop", "--when-done"], environment: environment) != nil
        else { return }
        for _ in 0..<120 {
            if await MacProcess.status(helper, ["daemon", "status"], environment: environment) != 0 { return }
            try? await Task.sleep(for: .seconds(1))
        }
        _ = await MacProcess.status(helper, ["daemon", "stop", "--force"], environment: environment)
    }

    public func openInTerminal(_ command: String) async throws(MacUpdateError) {
        let script = FileManager.default.temporaryDirectory.appending(path: "outwright-\(UUID().uuidString).command")
        let text = "#!/bin/sh\n\(command)\necho\necho 'Press Return to close this window.'\nread -r _\n"
        do {
            try Data(text.utf8).write(to: script, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            throw .failed(String(localized: "Terminal could not be opened.", bundle: .module))
        }
        guard await MainActor.run(body: { NSWorkspace.shared.open(script) }) else {
            throw .failed(String(localized: "Terminal could not be opened.", bundle: .module))
        }
    }

    public func open(_ url: URL) async {
        _ = await MainActor.run { NSWorkspace.shared.open(url) }
    }

    public func keepOpenWork() async -> Bool {
        await MacAppDelegate.keepOpenWork()
    }

    public func relaunch(_ app: URL) async {
        await afterQuit("open \(CommandLineLinks.shellQuoted(app.path))")
        // What was open was kept before the daemon stopped: with the daemon gone nothing more can be,
        // so the Quit waits for nothing and the new version starts.
        await MainActor.run { MacAppDelegate.quit(whateverIsOpen: true) }
    }

    public func removeAfterQuit(_ paths: [String]) async {
        guard !paths.isEmpty else { return }
        await afterQuit("rm -rf " + paths.map(CommandLineLinks.shellQuoted).joined(separator: " "))
    }

    /// Runs command in /bin/sh once this process has gone, if it goes within two minutes (a quit the
    /// owner keeps from happening does nothing later).
    private func afterQuit(_ command: String) async {
        let pid = ProcessInfo.processInfo.processIdentifier
        let wait = "i=0; while kill -0 \(pid) 2>/dev/null; do i=$((i+1)); [ $i -gt 600 ] && exit 0; sleep 0.2; done"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "\(wait); \(command)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    public func forget() async throws(MacUpdateError) {
        try await forgetSecrets()
    }

    public func moveToBin(_ url: URL) async throws(MacUpdateError) {
        do {
            _ = try await NSWorkspace.shared.recycle([url])
        } catch {
            throw .failed(String(localized: "Outwright could not be moved to the Bin.", bundle: .module))
        }
    }

    public func remove(_ paths: [String]) async throws(MacUpdateError) {
        var failure: String?
        for path in paths where FileManager.default.fileExists(atPath: path) {
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                failure = failure ?? error.localizedDescription
            }
        }
        if let failure { throw .failed(failure) }
    }
}

extension MacProcess {
    /// The program's exit status once it has run, nil when it could not be started.
    static func status(_ path: String, _ arguments: [String], environment: [String: String]) async -> Int32? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.environment = environment
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            process.waitUntilExit()
            return process.terminationStatus
        }.value
    }
}
