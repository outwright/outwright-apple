// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightMacShell

private let brew = URL(fileURLWithPath: "/opt/homebrew/bin/brew")
private let app = URL(fileURLWithPath: "/Applications/Outwright.app")
private let home = URL(fileURLWithPath: "/Users/ann/Library/Application Support/Outwright")
private let linkCommand = "case \"$(readlink '/usr/local/bin/outwright')\" in x) rm x;; *) exit 1;; esac"
private let removeApp = "rm -rf '/Applications/Outwright.app' && /usr/sbin/pkgutil --forget app.outwright.outwright.pkg"

@MainActor
private func uninstaller(
    _ system: FakeMacSystem, _ admin: FakeAdministrator, link: String? = nil, unlinkFails: Bool = false
) -> MacUninstaller {
    MacUninstaller(system: system, administrator: admin, home: home) { () throws(MacUpdateError) -> String? in
        if unlinkFails { throw .failed("read-only") }
        return link
    }
}

@MainActor
@Suite struct MacUninstallerTests {
    @Test func homebrewUninstallsInTerminalLeavingItsOwnLink() async {
        let system = FakeMacSystem()
        let admin = FakeAdministrator(answer: .done)
        let plain = await uninstaller(system, admin, link: linkCommand)
            .uninstall(installation: .homebrew(brew: brew), removingData: false, app: app)
        #expect(plain == .handedToTerminal)
        #expect(system.log == ["terminal '/opt/homebrew/bin/brew' uninstall outwright"])

        let zap = FakeMacSystem()
        let all = await uninstaller(zap, admin)
            .uninstall(installation: .homebrew(brew: brew), removingData: true, app: app)
        #expect(all == .handedToTerminal)
        #expect(zap.log == ["terminal '/opt/homebrew/bin/brew' uninstall --zap outwright"])
        #expect(admin.asked.withLock { $0 }.isEmpty)
    }

    @Test func theInstallerRemovesTheAppFirstThenThePasswordsAndTheData() async {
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
    }

    @Test func withoutTheDataItStays() async {
        let system = FakeMacSystem()
        let admin = FakeAdministrator(answer: .done)
        let outcome = await uninstaller(system, admin)
            .uninstall(installation: .installer, removingData: false, app: app)
        #expect(outcome == .removed)
        #expect(system.log == ["hold", "stop"])
        #expect(admin.asked.withLock { $0 } == [removeApp])
    }

    @Test func anOwnBuildGoesToTheBin() async {
        let system = FakeMacSystem()
        let admin = FakeAdministrator(answer: .done)
        let elsewhere = URL(fileURLWithPath: "/Users/ann/dev/.build/mac/Outwright.app")
        let outcome = await uninstaller(system, admin)
            .uninstall(installation: .ownBuild, removingData: false, app: elsewhere)
        #expect(outcome == .removed)
        #expect(system.log == ["hold", "bin /Users/ann/dev/.build/mac/Outwright.app", "stop"])
        #expect(admin.asked.withLock { $0 }.isEmpty)
    }

    @Test func aCancelledPromptLosesNothing() async {
        let system = FakeMacSystem()
        let outcome = await uninstaller(system, FakeAdministrator(answer: .declined))
            .uninstall(installation: .installer, removingData: true, app: app)
        #expect(outcome == .cancelled)
        #expect(system.log == ["hold", "release"])
    }

    @Test func aCancelledLinkPromptLeavesAnOwnBuildInPlace() async {
        let system = FakeMacSystem()
        let outcome = await uninstaller(system, FakeAdministrator(answer: .declined), link: linkCommand)
            .uninstall(installation: .ownBuild, removingData: true, app: app)
        #expect(outcome == .cancelled)
        #expect(system.log == ["hold", "release"])
    }

    @Test func passwordsThatWereNotRemovedAreSaid() async {
        let system = FakeMacSystem(forgetFails: true)
        let outcome = await uninstaller(system, FakeAdministrator(answer: .done))
            .uninstall(installation: .installer, removingData: true, app: app)
        guard case .removedKeepingPasswords = outcome else {
            Issue.record("outcome \(outcome)")
            return
        }
        #expect(system.log.contains("stop"))
    }

    @Test func dataThatCouldNotBeRemovedIsNotCalledRemoved() async {
        let system = FakeMacSystem(removeFails: true)
        let outcome = await uninstaller(system, FakeAdministrator(answer: .done))
            .uninstall(installation: .installer, removingData: true, app: app)
        guard case .removedKeepingData = outcome else {
            Issue.record("outcome \(outcome)")
            return
        }
        #expect(system.log.contains("stop"))
    }

    @Test func aLinkThatCouldNotBeRemovedStopsTheUninstallLosingNothing() async {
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
}
