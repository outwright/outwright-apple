// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization

@testable import OutwrightMacShell
@testable import OutwrightUI

/// The system's administrator prompt, answering as told and recording what it was asked to run.
final class FakeAdministrator: AdministratorRunning {
    let answer: CommandLineLinks.AdministratorResult
    let asked = Mutex<[String]>([])

    init(answer: CommandLineLinks.AdministratorResult) {
        self.answer = answer
    }

    func run(_ command: String) async -> CommandLineLinks.AdministratorResult {
        asked.withLock { $0.append(command) }
        return answer
    }
}

/// A home in a temporary folder: the app's helper, a `bin` on the path and the app's resources.
struct TemporaryHome {
    let root: URL
    let helper: URL
    let bin: URL
    let resources: URL
    var link: URL { bin.appending(path: "outwright") }
    var links: CommandLineLinks { CommandLineLinks(helper: helper, link: link) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "mac-cl-\(UUID().uuidString)")
        bin = root.appending(path: "bin")
        resources = root.appending(path: "Resources")
        helper = root.appending(path: "Outwright.app/Contents/Helpers/outwright")
        for folder in [bin, resources, helper.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("#!/bin/sh\n".utf8).write(to: helper)
    }

    func remove() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        try? FileManager.default.removeItem(at: root)
    }
}

/// A Mac that records what it is asked to do, in order.
final class FakeMacSystem: MacSystem {
    let calls = Mutex<[String]>([])
    let team: String?
    let forgetFails: Bool
    /// Removing the data fails.
    let removeFails: Bool
    /// A real file the download answers, for a test that runs the install.
    let downloaded: URL?
    /// What is open in the app cannot be kept.
    let keepFails: Bool

    init(
        team: String? = "TEAM123456", forgetFails: Bool = false, removeFails: Bool = false, downloaded: URL? = nil,
        keepFails: Bool = false
    ) {
        self.keepFails = keepFails
        self.team = team
        self.forgetFails = forgetFails
        self.removeFails = removeFails
        self.downloaded = downloaded
    }

    var log: [String] { calls.withLock { $0 } }
    private func record(_ call: String) { calls.withLock { $0.append(call) } }

    func download(_ url: URL) async throws(MacUpdateError) -> URL {
        record("download \(url.lastPathComponent)")
        return downloaded ?? URL(fileURLWithPath: "/tmp/dl/\(url.lastPathComponent)")
    }
    func installerTeam(of pkg: URL) async -> String? {
        record("team \(pkg.lastPathComponent)")
        return team
    }
    func stopDaemon() async { record("stop") }
    func keepOpenWork() async -> Bool {
        record("keep")
        return !keepFails
    }
    func hold() async { record("hold") }
    func release() async { record("release") }
    func openInTerminal(_ command: String) async throws(MacUpdateError) { record("terminal \(command)") }
    func open(_ url: URL) async { record("open \(url.absoluteString)") }
    func relaunch(_ app: URL) async { record("relaunch \(app.path)") }
    func forget() async throws(MacUpdateError) {
        record("forget")
        if forgetFails { throw .failed("declined") }
    }
    func moveToBin(_ url: URL) async throws(MacUpdateError) { record("bin \(url.path)") }
    func remove(_ paths: [String]) async throws(MacUpdateError) {
        record("remove \(paths.joined(separator: ","))")
        if removeFails { throw .failed("not permitted") }
    }
    func removeAfterQuit(_ paths: [String]) async { record("after quit \(paths.count)") }
    func discard(_ download: URL) async { record("discard \(download.lastPathComponent)") }
}

/// Runs the command as the owner (the stand-ins need no root), after `before`.
final class ShellAdministrator: AdministratorRunning {
    let before: @Sendable () -> Void

    init(before: @escaping @Sendable () -> Void) {
        self.before = before
    }

    func run(_ command: String) async -> CommandLineLinks.AdministratorResult {
        before()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .failed("not run") }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? .done : .failed("exit \(process.terminationStatus)")
    }
}

/// An engine host that hands out nothing: the app's model is never started in these tests.
struct IdleEngineHost: EngineHosting {
    func connection() throws(EngineHostFailure) -> any EngineConnection { throw EngineHostFailure(reason: "none") }
    func suspend(grace: Duration) async throws(EngineHostFailure) {}
    func resume() async throws(EngineHostFailure) {}
}

extension AppModel {
    /// The Mac's model on a scripted engine that has not started.
    @MainActor static func mac() -> AppModel {
        let app = AppModel(client: AppModel.engineClient(ScriptedEngine()), host: IdleEngineHost())
        app.capabilities = .mac
        return app
    }
}

/// An editor holding unsaved work whose save waits until the test lets it finish. The wait ends at
/// the hang guard, so a save nobody finishes fails the test.
@MainActor
final class HeldEditor: UnsavedWork {
    var hasChanges = true
    private let finished = TestGate()
    private var result = false
    private(set) var asked = false

    func saveForQuit() async -> Bool {
        asked = true
        await finished.wait()
        return result
    }

    func finishSave(_ saved: Bool) {
        result = saved
        finished.open()
    }
}

/// The system as Quit sees it, recording what Quit did.
@MainActor
final class QuitSystem {
    var sheetOpen = false
    var choice = UnsavedChoice.discard
    private(set) var asked = 0
    private(set) var terminated = 0
    /// What the app's delegate answered when the terminate came, as AppKit asks it.
    private(set) var terminateAnswers: [Bool] = []
    private(set) var answers: [(event: Int, quits: Bool)] = []
    /// Whether the windows are on screen, and the order Quit hid, showed and terminated in.
    private(set) var windowsShown = true
    private(set) var steps: [String] = []
    /// Whether the Q of ⌘Q is still held down.
    var quitKeyDown = false
    weak var quit: MacQuit?

    var system: MacQuit.System {
        MacQuit.System(
            terminate: { [self] in
                terminated += 1
                steps.append("terminate")
                if let quit { terminateAnswers.append(quit.shouldTerminate()) }
            },
            sheetOpen: { [self] in sheetOpen },
            askAboutUnsavedWork: { [self] in
                asked += 1
                return choice
            },
            answer: { [self] event, quits in answers.append((event, quits)) },
            hideWindows: { [self] in
                windowsShown = false
                steps.append("hide")
            },
            showWindows: { [self] in
                windowsShown = true
                steps.append("show")
            },
            quitKeyDown: { [self] in quitKeyDown })
    }

    /// Waits for Quit to have decided `count` times.
    func decided(_ count: Int = 1, fileID: String = #fileID, line: Int = #line) async throws {
        try await waitUntil("Quit to decide", fileID: fileID, line: line) { terminated + answers.count >= count }
    }
}

/// An app bundle in a temporary folder whose helper, `outwrightd`, notes in its home that it ran.
struct FakeBundle {
    let root: URL
    let home: URL
    var started: URL { home.appending(path: "started") }

    init(helper: Bool = true) throws {
        let id = UUID().uuidString.prefix(8)
        root = URL(fileURLWithPath: "/tmp/ow-app-\(id)/Outwright.app", isDirectory: true)
        home = URL(fileURLWithPath: "/tmp/ow-home-\(id)", isDirectory: true)
        let helpers = root.appending(path: "Contents/Helpers", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        guard helper else { return }
        let script = helpers.appending(path: "outwrightd")
        try Data("#!/bin/sh\ntouch \"$OUTWRIGHT_HOME/started\"\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    /// Waits until the helper has started.
    func helperRan(fileID: String = #fileID, line: Int = #line) async throws {
        try await waitUntilAsync("the helper started", fileID: fileID, line: line) {
            FileManager.default.fileExists(atPath: self.started.path)
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
        try? FileManager.default.removeItem(at: home)
    }
}
