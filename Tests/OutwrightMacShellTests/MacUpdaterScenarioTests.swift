// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

private let release = MacRelease(
    version: MacVersion(0, 3, 0), page: URL(fileURLWithPath: "/release-page"),
    installer: URL(fileURLWithPath: "/download/Outwright-0.3.0.pkg"))
private let brew = URL(fileURLWithPath: "/opt/homebrew/bin/brew")
private let app = URL(fileURLWithPath: "/Applications/Outwright.app")
private let home = URL(fileURLWithPath: "/Users/ann/Library/Application Support/Outwright")
private let linkCommand = "case \"$(readlink '/usr/local/bin/outwright')\" in x) rm x;; *) exit 1;; esac"
private let removeApp = "rm -rf '/Applications/Outwright.app' && /usr/sbin/pkgutil --forget app.outwright.outwright.pkg"

/// What the Mac app does to update and to uninstall itself, against a Mac that records what it is asked.
@MainActor
@Suite struct MacUpdaterScenarioTests {
    func updater(
        _ system: FakeMacSystem, _ admin: any AdministratorRunning = FakeAdministrator(answer: .done),
        team: String? = "TEAM123456", tools: InstallTools? = nil
    ) -> MacUpdater {
        if let tools { return MacUpdater(system: system, administrator: admin, installerTeam: team, tools: tools) }
        return MacUpdater(system: system, administrator: admin, installerTeam: team)
    }

    func uninstaller(
        _ system: FakeMacSystem, _ admin: FakeAdministrator, link: String? = nil, unlinkFails: Bool = false
    ) -> MacUninstaller {
        MacUninstaller(system: system, administrator: admin, home: home) { () throws(MacUpdateError) -> String? in
            if unlinkFails { throw .failed("read-only") }
            return link
        }
    }

    @Test(.scenario) func updatingAndUninstalling() async throws {
        try await step("Homebrew updates in Terminal without asking for rights") {
            let system = FakeMacSystem()
            let admin = FakeAdministrator(answer: .done)
            let outcome = await updater(system, admin).update(to: release, installation: .homebrew(brew: brew))
            #expect(outcome == .handedToTerminal)
            #expect(system.log == ["terminal '/opt/homebrew/bin/brew' upgrade -y outwright"])
            #expect(admin.asked.withLock { $0 }.isEmpty)
        }

        try await step("the installer is checked, then installed with the daemon stopped") {
            let system = FakeMacSystem()
            let admin = FakeAdministrator(answer: .done)
            let outcome = await updater(system, admin).update(to: release, installation: .installer)
            #expect(outcome == .installed)
            #expect(system.log == [
                "download Outwright-0.3.0.pkg", "team Outwright-0.3.0.pkg", "keep", "hold", "stop",
                "discard Outwright-0.3.0.pkg", "relaunch /Applications/Outwright.app"
            ])
            #expect(admin.asked.withLock { $0 }.count == 1)
        }

        try await step("the package installed is the one checked, so a download swapped after the check installs nothing") {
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
                let admin = ShellAdministrator { if swapped { try? Data("evil".utf8).write(to: download) } }
                let outcome = await updater(FakeMacSystem(downloaded: download), admin, tools: tools)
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

        try await step("an installer of another team, an open message that cannot be kept and no installer team stop before anything stops") {
            for team in ["OTHERTEAM1", nil] as [String?] {
                let system = FakeMacSystem(team: team)
                let admin = FakeAdministrator(answer: .done)
                let outcome = await updater(system, admin).update(to: release, installation: .installer)
                guard case .refused = outcome else {
                    Issue.record("\(String(describing: team)): \(outcome)")
                    continue
                }
                #expect(!system.log.contains("stop") && !system.log.contains("hold"))
                #expect(system.log.last == "discard Outwright-0.3.0.pkg")
                #expect(admin.asked.withLock { $0 }.isEmpty)
            }
            let keeping = FakeMacSystem(keepFails: true)
            let admin = FakeAdministrator(answer: .done)
            #expect(await updater(keeping, admin).update(to: release, installation: .installer) == .cancelled)
            #expect(!keeping.log.contains("stop") && !keeping.log.contains("hold"))
            #expect(keeping.log.last == "discard Outwright-0.3.0.pkg")
            #expect(admin.asked.withLock { $0 }.isEmpty)

            let noTeam = FakeMacSystem()
            #expect(await updater(noTeam, team: nil).update(to: release, installation: .installer) == .openedReleasePage)
        }

        try await step("a cancelled install starts the daemon again; without an installer the release page opens") {
            let system = FakeMacSystem()
            let outcome = await updater(system, FakeAdministrator(answer: .declined))
                .update(to: release, installation: .installer)
            #expect(outcome == .cancelled)
            #expect(system.log.suffix(3) == ["stop", "discard Outwright-0.3.0.pkg", "release"])

            let noInstaller = MacRelease(version: release.version, page: release.page, installer: nil)
            for (installation, wanted) in [(MacInstallation.installer, noInstaller), (.ownBuild, release)] {
                let page = FakeMacSystem()
                #expect(await updater(page).update(to: wanted, installation: installation) == .openedReleasePage)
                #expect(page.log == ["open \(release.page.absoluteString)"])
            }
        }

        try await step("the signing team is read from Apple's chain and nothing else") {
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
            #expect(MacUpdater.team(inSignature: signed.replacing("(TEAM123456)", with: "(TEAM 12)")) == nil)
            let untrusted = signed.replacing(
                "signed by a developer certificate issued by Apple for distribution", with: "signed by untrusted certificate")
            #expect(MacUpdater.team(inSignature: untrusted) == nil)
            #expect(MacUpdater.team(inSignature: signed.replacing("2. Developer ID Certification Authority", with: "2. Some Other CA")) == nil)
        }

        try await step("the installer's uninstall removes the app first, then the passwords and the data; without the data it stays") {
            let system = FakeMacSystem()
            let admin = FakeAdministrator(answer: .done)
            let outcome = await uninstaller(system, admin, link: linkCommand)
                .uninstall(installation: .installer, removingData: true, app: app)
            #expect(outcome == .removed)
            #expect(admin.asked.withLock { $0 } == ["\(removeApp) && \(linkCommand)"])
            let support = "/Users/ann/Library/Application Support"
            #expect(system.log == [
                "hold", "forget", "stop", "remove \(home.path),\(support)/app.outwright.outwright", "after quit 2"
            ])

            let kept = FakeMacSystem()
            let keptAdmin = FakeAdministrator(answer: .done)
            #expect(await uninstaller(kept, keptAdmin).uninstall(installation: .installer, removingData: false, app: app) == .removed)
            #expect(kept.log == ["hold", "stop"])
            #expect(keptAdmin.asked.withLock { $0 } == [removeApp])
        }

        try await step("an own build goes to the bin, Homebrew uninstalls in Terminal leaving its link") {
            let system = FakeMacSystem()
            let admin = FakeAdministrator(answer: .done)
            let elsewhere = URL(fileURLWithPath: "/Users/ann/dev/.build/mac/Outwright.app")
            #expect(await uninstaller(system, admin).uninstall(installation: .ownBuild, removingData: false, app: elsewhere) == .removed)
            #expect(system.log == ["hold", "bin /Users/ann/dev/.build/mac/Outwright.app", "stop"])
            #expect(admin.asked.withLock { $0 }.isEmpty)

            let plain = FakeMacSystem()
            let outcome = await uninstaller(plain, admin, link: linkCommand)
                .uninstall(installation: .homebrew(brew: brew), removingData: false, app: app)
            #expect(outcome == .handedToTerminal)
            #expect(plain.log == ["terminal '/opt/homebrew/bin/brew' uninstall outwright"])
            let zap = FakeMacSystem()
            #expect(await uninstaller(zap, admin).uninstall(installation: .homebrew(brew: brew), removingData: true, app: app) == .handedToTerminal)
            #expect(zap.log == ["terminal '/opt/homebrew/bin/brew' uninstall --zap outwright"])
            #expect(admin.asked.withLock { $0 }.isEmpty)
        }

        try await step("a cancelled prompt, also the link's, loses nothing") {
            let system = FakeMacSystem()
            let outcome = await uninstaller(system, FakeAdministrator(answer: .declined))
                .uninstall(installation: .installer, removingData: true, app: app)
            #expect(outcome == .cancelled)
            #expect(system.log == ["hold", "release"])

            let own = FakeMacSystem()
            let link = await uninstaller(own, FakeAdministrator(answer: .declined), link: linkCommand)
                .uninstall(installation: .ownBuild, removingData: true, app: app)
            #expect(link == .cancelled)
            #expect(own.log == ["hold", "release"])
        }

        try await step("passwords or data not removed are said, and a link that cannot be removed stops the uninstall") {
            let passwords = FakeMacSystem(forgetFails: true)
            let kept = await uninstaller(passwords, FakeAdministrator(answer: .done))
                .uninstall(installation: .installer, removingData: true, app: app)
            guard case .removedKeepingPasswords = kept else {
                Issue.record("outcome \(kept)")
                return
            }
            #expect(passwords.log.contains("stop"))

            let data = FakeMacSystem(removeFails: true)
            let left = await uninstaller(data, FakeAdministrator(answer: .done))
                .uninstall(installation: .installer, removingData: true, app: app)
            guard case .removedKeepingData = left else {
                Issue.record("outcome \(left)")
                return
            }
            #expect(data.log.contains("stop"))

            for installation in [MacInstallation.installer, .ownBuild] {
                let system = FakeMacSystem()
                let admin = FakeAdministrator(answer: .done)
                let outcome = await uninstaller(system, admin, unlinkFails: true)
                    .uninstall(installation: installation, removingData: true, app: app)
                guard case .failed = outcome else {
                    Issue.record("outcome \(outcome)")
                    continue
                }
                #expect(system.log == ["hold", "release"])
                #expect(admin.asked.withLock { $0 }.isEmpty)
            }
        }

        try await step("an uninstall quits whatever is open") {
            let quits = Mutex<[Bool]>([])
            let updates = MacUpdates(
                version: "0.2.3", settings: MacUpdateSettings(repository: "outwright/outwright-apple", installerTeam: nil),
                fetch: { _ throws(MacReleaseError) in throw .unreachable }, system: FakeMacSystem(),
                administrator: FakeAdministrator(answer: .done), home: URL(fileURLWithPath: "/tmp/home"),
                installation: { .ownBuild }, unlink: { nil }, quit: { whatever in quits.withLock { $0.append(whatever) } })
            updates.askToUninstall()
            await updates.uninstall()
            updates.dismiss()
            #expect(quits.withLock { $0 } == [true])
        }
    }
}
