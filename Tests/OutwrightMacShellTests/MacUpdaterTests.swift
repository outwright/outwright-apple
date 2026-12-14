// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Synchronization
import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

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
private final class ShellAdministrator: AdministratorRunning {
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

private let release = MacRelease(
    version: MacVersion(0, 3, 0),
    page: URL(fileURLWithPath: "/release-page"),
    installer: URL(fileURLWithPath: "/download/Outwright-0.3.0.pkg"))
private let brew = URL(fileURLWithPath: "/opt/homebrew/bin/brew")

@MainActor
@Suite struct MacUpdaterTests {
    @Test func homebrewUpdatesInTerminal() async {
        let system = FakeMacSystem()
        let admin = FakeAdministrator(answer: .done)
        let outcome = await MacUpdater(system: system, administrator: admin, installerTeam: "TEAM123456")
            .update(to: release, installation: .homebrew(brew: brew))
        #expect(outcome == .handedToTerminal)
        #expect(system.log == ["terminal '/opt/homebrew/bin/brew' upgrade -y outwright"])
        #expect(admin.asked.withLock { $0 }.isEmpty)
    }

    @Test func theInstallerIsCheckedThenInstalledWithTheDaemonStopped() async {
        let system = FakeMacSystem()
        let admin = FakeAdministrator(answer: .done)
        let outcome = await MacUpdater(system: system, administrator: admin, installerTeam: "TEAM123456")
            .update(to: release, installation: .installer)
        #expect(outcome == .installed)
        #expect(system.log == [
            "download Outwright-0.3.0.pkg", "team Outwright-0.3.0.pkg", "keep", "hold", "stop",
            "discard Outwright-0.3.0.pkg",
            "relaunch /Applications/Outwright.app"
        ])
        #expect(admin.asked.withLock { $0 }.count == 1)
    }

    /// The package installed is the one checked: the install copies it where only root may write,
    /// checks the copy and installs the copy, so a download swapped after the app's check installs
    /// nothing. Run here as the owner, with stand-ins for pkgutil and installer.
    @Test func testUpdaterInstallsTheCheckedFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "updater-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let installed = folder.appending(path: "installed.log")
        let pkgutil = folder.appending(path: "pkgutil")
        let signature = [
            "Package \"Outwright.pkg\":",
            "   Status: signed by a developer certificate issued by Apple for distribution",
            "   Certificate Chain:", "    1. Developer ID Installer: Example Widgets AB (TEAM123456)",
            "    2. Developer ID Certification Authority", "    3. Apple Root CA"
        ].map { "echo '\($0)'" }.joined(separator: "\n")
        try "#!/bin/sh\n[ \"$(cat \"$2\")\" = good ] || { echo '   Status: no signature'; exit 1; }\n\(signature)\n"
            .write(to: pkgutil, atomically: true, encoding: .utf8)
        let installer = folder.appending(path: "installer")
        try "#!/bin/sh\ncat \"$2\" >> '\(installed.path)'\n".write(to: installer, atomically: true, encoding: .utf8)
        for tool in [pkgutil, installer] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }
        let tools = InstallTools(pkgutil: pkgutil.path, installer: installer.path, scratch: folder.path)

        for swapped in [false, true] {
            try? FileManager.default.removeItem(at: installed)
            let download = folder.appending(path: "Outwright-0.3.0.pkg")
            try Data("good".utf8).write(to: download)
            let system = FakeMacSystem(downloaded: download)
            let admin = ShellAdministrator { if swapped { try? Data("evil".utf8).write(to: download) } }
            let outcome = await MacUpdater(
                system: system, administrator: admin, installerTeam: "TEAM123456", tools: tools)
                .update(to: release, installation: .installer)
            let log = (try? String(contentsOf: installed, encoding: .utf8)) ?? ""
            if swapped {
                #expect(log.isEmpty, "the swapped download was installed")
                #expect(outcome != .installed)
            } else {
                #expect(log == "good")
                #expect(outcome == .installed)
            }
        }
    }

    @Test func anInstallerOfAnotherTeamIsRefusedBeforeAnythingStops() async {
        for team in ["OTHERTEAM1", nil] as [String?] {
            let system = FakeMacSystem(team: team)
            let admin = FakeAdministrator(answer: .done)
            let outcome = await MacUpdater(system: system, administrator: admin, installerTeam: "TEAM123456")
                .update(to: release, installation: .installer)
            guard case .refused = outcome else {
                Issue.record("\(String(describing: team)): \(outcome)")
                continue
            }
            #expect(!system.log.contains("stop") && !system.log.contains("hold"))
            #expect(system.log.last == "discard Outwright-0.3.0.pkg")
            #expect(admin.asked.withLock { $0 }.isEmpty)
        }
    }

    /// What is open in the app (a message being written) is kept while the daemon still runs; when
    /// it cannot be, nothing is stopped or installed and the update can be asked again, the
    /// message's window saying why.
    @Test func anOpenMessageThatCannotBeKeptStopsTheUpdateBeforeAnythingStops() async {
        let system = FakeMacSystem(keepFails: true)
        let admin = FakeAdministrator(answer: .done)
        let outcome = await MacUpdater(system: system, administrator: admin, installerTeam: "TEAM123456")
            .update(to: release, installation: .installer)
        #expect(outcome == .cancelled)
        #expect(!system.log.contains("stop") && !system.log.contains("hold"))
        #expect(system.log.last == "discard Outwright-0.3.0.pkg")
        #expect(admin.asked.withLock { $0 }.isEmpty)
    }

    @Test func aCancelledInstallStartsTheDaemonAgain() async {
        let system = FakeMacSystem()
        let outcome = await MacUpdater(
            system: system, administrator: FakeAdministrator(answer: .declined), installerTeam: "TEAM123456"
        ).update(to: release, installation: .installer)
        #expect(outcome == .cancelled)
        #expect(system.log.suffix(3) == ["stop", "discard Outwright-0.3.0.pkg", "release"])
    }

    @Test func withoutAnInstallerTheReleasePageOpens() async {
        let noInstaller = MacRelease(version: release.version, page: release.page, installer: nil)
        for (installation, wanted) in [(MacInstallation.installer, noInstaller), (.ownBuild, release)] {
            let system = FakeMacSystem()
            let outcome = await MacUpdater(
                system: system, administrator: FakeAdministrator(answer: .done), installerTeam: "TEAM123456"
            ).update(to: wanted, installation: installation)
            #expect(outcome == .openedReleasePage)
            #expect(system.log == ["open \(release.page.absoluteString)"])
        }
    }

    @Test func aBuildWithoutAnInstallerTeamNeverInstalls() async {
        let system = FakeMacSystem()
        let outcome = await MacUpdater(
            system: system, administrator: FakeAdministrator(answer: .done), installerTeam: nil
        ).update(to: release, installation: .installer)
        #expect(outcome == .openedReleasePage)
    }

    @Test func theSigningTeamIsReadFromTheSignature() {
        let signed = """
            Package "Outwright-0.3.0.pkg":
               Status: signed by a developer certificate issued by Apple for distribution
               Notarization: trusted by the Apple notary service
               Certificate Chain:
                1. Developer ID Installer: Example Widgets AB (TEAM123456)
                   Expires: 2031-01-01 00:00:00 +0000
                2. Developer ID Certification Authority
                   Expires: 2031-01-01 00:00:00 +0000
                3. Apple Root CA
                   Expires: 2035-01-01 00:00:00 +0000
            """
        #expect(MacUpdater.team(inSignature: signed) == "TEAM123456")
        #expect(MacUpdater.team(inSignature: "Package \"x.pkg\":\n   Status: no signature") == nil)
        let spoofed = signed.replacing("(TEAM123456)", with: "(TEAM 12)")
        #expect(MacUpdater.team(inSignature: spoofed) == nil)
        // A certificate anyone can make, named as ours: not Apple's chain, so no team.
        let untrusted = signed.replacing(
            "signed by a developer certificate issued by Apple for distribution",
            with: "signed by untrusted certificate")
        #expect(MacUpdater.team(inSignature: untrusted) == nil)
        let otherChain = signed.replacing("2. Developer ID Certification Authority", with: "2. Some Other CA")
        #expect(MacUpdater.team(inSignature: otherChain) == nil)
    }
}
