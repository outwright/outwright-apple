// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightMacShell

/// A Mac whose files and installer receipt are given.
private func probe(files: Set<String> = [], receipt: String? = nil) -> MacInstallationProbe {
    MacInstallationProbe(fileExists: { files.contains($0) }, receiptVersion: { receipt })
}

private let applications = "/Applications/Outwright.app"

@Suite struct MacInstallationTests {
    @Test func aCaskAtTheRunningVersionIsHomebrew() async {
        let arm = await MacInstallation.detect(
            appPath: applications, version: "0.3.0", probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.3.0", "/opt/homebrew/bin/brew"]))
        #expect(arm == .homebrew(brew: URL(fileURLWithPath: "/opt/homebrew/bin/brew")))
        let intel = await MacInstallation.detect(
            appPath: applications, version: "0.3.0", probe: probe(files: ["/usr/local/Caskroom/outwright/0.3.0", "/usr/local/bin/brew"]))
        #expect(intel == .homebrew(brew: URL(fileURLWithPath: "/usr/local/bin/brew")))
    }

    @Test func aReceiptAtTheRunningVersionIsTheInstaller() async {
        let found = await MacInstallation.detect(
            appPath: applications, version: "0.3.0", probe: probe(receipt: "0.3.0"))
        #expect(found == .installer)
    }

    @Test func aCaskBesideAReceiptIsHomebrew() async {
        let found = await MacInstallation.detect(
            appPath: applications, version: "0.3.0",
            probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.3.0", "/opt/homebrew/bin/brew"], receipt: "0.3.0"))
        #expect(found == .homebrew(brew: URL(fileURLWithPath: "/opt/homebrew/bin/brew")))
    }

    @Test func aLeftoverAtAnotherVersionIsAnOwnBuild() async {
        let cask = await MacInstallation.detect(
            appPath: applications, version: "0.3.0", probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.2.3"]))
        #expect(cask == .ownBuild)
        let receipt = await MacInstallation.detect(
            appPath: applications, version: "0.3.0", probe: probe(receipt: "0.2.3"))
        #expect(receipt == .ownBuild)
    }

    @Test func aBuildThatIsNotAReleaseIsAnOwnBuild() async {
        let found = await MacInstallation.detect(
            appPath: applications, version: "0.3.0-abc1234",
            probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.3.0-abc1234"], receipt: "0.3.0-abc1234"))
        #expect(found == .ownBuild)
    }

    @Test func anAppOutsideApplicationsIsAnOwnBuild() async {
        let found = await MacInstallation.detect(
            appPath: "/Users/ann/dev/outwright/.build/mac/Outwright.app", version: "0.3.0",
            probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.3.0", "/opt/homebrew/bin/brew"], receipt: "0.3.0"))
        #expect(found == .ownBuild)
    }

    @Test func aCaskWithoutItsBrewIsNotHomebrew() async {
        let found = await MacInstallation.detect(
            appPath: applications, version: "0.3.0",
            probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.3.0"], receipt: "0.3.0"))
        #expect(found == .installer)
    }
}
