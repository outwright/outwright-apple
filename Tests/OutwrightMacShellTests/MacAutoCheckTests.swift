// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightMacShell

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let release = MacRelease(version: MacVersion(0, 3, 0), page: URL(fileURLWithPath: "/page"), installer: nil)

@Suite struct MacAutoCheckTests {
    @Test func aCheckIsDueOnceADayWhileOn() {
        #expect(!MacAutoCheck.isDue(enabled: false, last: nil, now: now))
        #expect(MacAutoCheck.isDue(enabled: true, last: nil, now: now))
        #expect(!MacAutoCheck.isDue(enabled: true, last: now.addingTimeInterval(-23 * 3600), now: now))
        #expect(MacAutoCheck.isDue(enabled: true, last: now.addingTimeInterval(-24 * 3600), now: now))
    }

    @Test func theAutomaticCheckIsOnUntilTheOwnerTurnsItOff() throws {
        let defaults = try #require(UserDefaults(suiteName: "auto-check-\(UUID().uuidString)"))
        #expect(MacAutoCheck.isEnabled(defaults))
        defaults.set(false, forKey: MacAutoCheck.enabledKey)
        #expect(!MacAutoCheck.isEnabled(defaults))
        defaults.set(true, forKey: MacAutoCheck.enabledKey)
        #expect(MacAutoCheck.isEnabled(defaults))
    }

    @Test func theSiteIsTheBuilds() {
        let full = MacUpdateSettings(build: BuildSettings(info: ["OutwrightUpdateEndpoint": "https://updates.example.org/api/mac"]))
        #expect(full.endpoint?.absoluteString == "https://updates.example.org/api/mac")
        for odd in ["", "$(OUTWRIGHT_UPDATE_ENDPOINT)", "http://updates.example.org/api/mac", "https://updates.example.org/api/mac?x=1", "not a url"] {
            #expect(MacUpdateSettings(build: BuildSettings(info: ["OutwrightUpdateEndpoint": odd])).endpoint == nil)
        }
    }

    @Test func eachVersionIsOfferedOnce() {
        #expect(MacAutoCheck.shouldOffer(release, lastOffered: nil))
        #expect(!MacAutoCheck.shouldOffer(release, lastOffered: "0.3.0"))
        #expect(MacAutoCheck.shouldOffer(release, lastOffered: "0.2.3"))
    }

    @Test func theReleaseRepositoryAndInstallerTeamAreTheBuilds() {
        let full = MacUpdateSettings(build: BuildSettings(info: [
            "OutwrightReleaseRepository": "outwright/outwright-apple", "OutwrightInstallerTeam": "TEAM123456"
        ]))
        #expect(full.repository == "outwright/outwright-apple")
        #expect(full.installerTeam == "TEAM123456")
        let open = MacUpdateSettings(build: BuildSettings(info: [
            "OutwrightReleaseRepository": "outwright/outwright-apple", "OutwrightInstallerTeam": ""
        ]))
        #expect(open.installerTeam == nil)
        let unset = MacUpdateSettings(
            build: BuildSettings(info: ["OutwrightInstallerTeam": "$(OUTWRIGHT_INSTALLER_TEAM)"]))
        #expect(unset.installerTeam == nil)
        #expect(unset.repository == nil)
        let odd = MacUpdateSettings(build: BuildSettings(info: ["OutwrightReleaseRepository": "a/b/../c"]))
        #expect(odd.repository == nil)
    }
}

@MainActor
@Suite struct MacUpdatesTests {
    private func updates(_ answer: Data?) -> MacUpdates {
        let fetch: MacReleaseFetch = { _ throws(MacReleaseError) in
            guard let answer else { throw .unreachable }
            return answer
        }
        return MacUpdates(
            version: "0.2.3", settings: MacUpdateSettings(repository: "outwright/outwright-apple", installerTeam: nil),
            fetch: fetch, system: FakeMacSystem(), administrator: FakeAdministrator(answer: .done),
            home: URL(fileURLWithPath: "/tmp/home"), installation: { .ownBuild }, unlink: { nil })
    }

    private static let latest = Data(#"""
        {"tag_name":"v0.3.0","html_url":"https://github.com/outwright/outwright-apple/releases/tag/v0.3.0","assets":[]}
        """#.utf8)

    @Test func aCheckShowsWhatItFound() async {
        let found = updates(Self.latest)
        await found.check()
        guard case .available(let release) = found.phase else {
            Issue.record("phase \(found.phase)")
            return
        }
        #expect(release.version == MacVersion(0, 3, 0))
        let offline = updates(nil)
        await offline.check()
        #expect(offline.phase == .failed)
    }

    @Test func aBuildWithoutARepositoryCannotCheck() async {
        let none = MacUpdates(
            version: "0.2.3", settings: MacUpdateSettings(repository: nil, installerTeam: nil),
            fetch: { _ throws(MacReleaseError) in throw .unreachable }, system: FakeMacSystem(),
            administrator: FakeAdministrator(answer: .done), home: URL(fileURLWithPath: "/tmp/home"),
            installation: { .ownBuild }, unlink: { nil })
        #expect(!none.canCheck)
        let siteOnly = MacUpdates(
            version: "0.2.3",
            settings: MacUpdateSettings(repository: nil, installerTeam: nil, endpoint: URL(string: "https://updates.example.org/api/mac")),
            fetch: { _ throws(MacReleaseError) in throw .unreachable }, system: FakeMacSystem(),
            administrator: FakeAdministrator(answer: .done), home: URL(fileURLWithPath: "/tmp/home"),
            installation: { .ownBuild }, unlink: { nil })
        #expect(siteOnly.canCheck)
    }

    @Test func aCheckReportsWhoAskedAndTheInstall() async throws {
        let asked = AskedURLs()
        let fetch: MacReleaseFetch = { url in
            await asked.add(url)
            return Data(#"{"version":"0.3.0","url":"","page":"https://github.com/outwright/outwright-apple/releases/tag/v0.3.0"}"#.utf8)
        }
        let updates = MacUpdates(
            version: "0.2.3",
            settings: MacUpdateSettings(repository: nil, installerTeam: nil, endpoint: URL(string: "https://updates.example.org/api/mac")),
            fetch: fetch, system: FakeMacSystem(), administrator: FakeAdministrator(answer: .done),
            home: URL(fileURLWithPath: "/tmp/home"), installation: { .ownBuild }, unlink: { nil },
            running: MacRunningSystem(osVersion: "15.7.1", arch: "x86_64"), device: "0b6c2d4e-8f10-4a2b-9c3d-5e6f7a8b9c0d")
        await updates.check(trigger: .automatic)
        await updates.check()
        guard case .available = updates.phase else {
            Issue.record("phase \(updates.phase)")
            return
        }
        let queries = await asked.urls.map { url in
            Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") })
        }
        #expect(queries.map { $0["trigger"] } == ["automatic", "clicked"])
        #expect(queries.allSatisfy { $0["version"] == "0.2.3" && $0["os_version"] == "15.7.1" && $0["arch"] == "x86_64" })
        #expect(queries.allSatisfy { $0["device"] == "0b6c2d4e-8f10-4a2b-9c3d-5e6f7a8b9c0d" })
    }

    /// After an uninstall the app quits whatever is open: the daemon is gone, so nothing can be kept.
    @Test func anUninstallQuitsWhateverIsOpen() async {
        var quits: [Bool] = []
        let updates = MacUpdates(
            version: "0.2.3", settings: MacUpdateSettings(repository: "outwright/outwright-apple", installerTeam: nil),
            fetch: { _ throws(MacReleaseError) in throw .unreachable }, system: FakeMacSystem(),
            administrator: FakeAdministrator(answer: .done), home: URL(fileURLWithPath: "/tmp/home"),
            installation: { .ownBuild }, unlink: { nil }, quit: { quits.append($0) })
        updates.askToUninstall()
        await updates.uninstall()
        updates.dismiss()
        #expect(quits == [true])
    }

    /// While a step runs, neither a check nor the uninstall's question replaces it, so no second
    /// update or uninstall can start beside it.
    @Test func nothingStartsWhileAStepRuns() async {
        let busy = updates(Self.latest)
        busy.phase = .working
        await busy.check()
        busy.askToUninstall()
        await busy.uninstall()
        #expect(busy.phase == .working)
        #expect(busy.isWorking)
    }
}

/// The addresses a fetch was asked for.
private actor AskedURLs {
    var urls: [URL] = []
    func add(_ url: URL) { urls.append(url) }
}
