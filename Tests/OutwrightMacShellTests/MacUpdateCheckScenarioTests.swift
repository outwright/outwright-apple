// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightUI
import Testing

@testable import OutwrightMacShell

private let repository = "outwright/outwright-apple"
private let releases = "https://github.com/\(repository)/releases"
private let endpoint = URL(string: "https://updates.example.org/api/mac")
private let device = "0b6c2d4e-8f10-4a2b-9c3d-5e6f7a8b9c0d"

/// GitHub's latest release, as releases/latest answers it, with the assets named.
private func latest(_ tag: String, assets: [String]) -> Data {
    let list = assets.map { #"{"name":"\#($0)","browser_download_url":"\#(releases)/download/\#(tag)/\#($0)"}"# }
    let json = #"{"tag_name":"\#(tag)","html_url":"\#(releases)/tag/\#(tag)","assets":[\#(list.joined(separator: ","))]}"#
    return Data(json.utf8)
}

/// The site's answer to GET /api/mac.
private func site(_ version: String, installer: String? = nil, page: String? = nil) -> Data {
    let url = installer ?? "\(releases)/download/v\(version)/Outwright-\(version).pkg"
    let page = page ?? "\(releases)/tag/v\(version)"
    return Data(#"{"version":"\#(version)","url":"\#(url)","page":"\#(page)"}"#.utf8)
}

/// The addresses a fetch was asked for.
private actor Asked {
    var urls: [URL] = []
    func add(_ url: URL) { urls.append(url) }
}

/// A Mac whose files and installer receipt are given.
private func probe(files: Set<String> = [], receipt: String? = nil) -> MacInstallationProbe {
    MacInstallationProbe(fileExists: { files.contains($0) }, receiptVersion: { receipt })
}

/// How the Mac app finds out there is a new release: what the build says, what the site and GitHub
/// answer, when a check is due and how the app was installed.
@MainActor
@Suite struct MacUpdateCheckScenarioTests {
    let report = MacCheckReport(
        appVersion: "0.3.2", system: MacRunningSystem(osVersion: "26.1.0", arch: "arm64"), device: device,
        trigger: .automatic)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func updates(
        settings: MacUpdateSettings = MacUpdateSettings(repository: repository, installerTeam: nil),
        fetch: @escaping MacReleaseFetch, running: MacRunningSystem = MacRunningSystem(osVersion: "15.7.1", arch: "x86_64"),
        faults: Faults? = nil
    ) -> MacUpdates {
        MacUpdates(
            version: "0.2.3", settings: settings, fetch: fetch, system: FakeMacSystem(),
            administrator: FakeAdministrator(answer: .done), home: URL(fileURLWithPath: "/tmp/home"),
            installation: { .ownBuild }, unlink: { nil }, running: running, device: device, faults: faults)
    }

    @Test(.scenario) func fromTheBuildsSettingsToWhatIsAvailable() async throws {
        try await step("the site, repository and installer team are the build's, an unset value is none") {
            let site = MacUpdateSettings(build: BuildSettings(info: ["OutwrightUpdateEndpoint": "https://updates.example.org/api/mac"]))
            #expect(site.endpoint?.absoluteString == "https://updates.example.org/api/mac")
            for odd in ["", "$(OUTWRIGHT_UPDATE_ENDPOINT)", "http://updates.example.org/api/mac", "https://updates.example.org/api/mac?x=1", "not a url"] {
                #expect(MacUpdateSettings(build: BuildSettings(info: ["OutwrightUpdateEndpoint": odd])).endpoint == nil)
            }
            let full = MacUpdateSettings(build: BuildSettings(info: [
                "OutwrightReleaseRepository": repository, "OutwrightInstallerTeam": "TEAM123456"
            ]))
            #expect(full.repository == repository)
            #expect(full.installerTeam == "TEAM123456")
            let open = MacUpdateSettings(build: BuildSettings(info: [
                "OutwrightReleaseRepository": repository, "OutwrightInstallerTeam": ""
            ]))
            #expect(open.installerTeam == nil)
            let unset = MacUpdateSettings(build: BuildSettings(info: ["OutwrightInstallerTeam": "$(OUTWRIGHT_INSTALLER_TEAM)"]))
            #expect(unset.installerTeam == nil && unset.repository == nil)
            #expect(MacUpdateSettings(build: BuildSettings(info: ["OutwrightReleaseRepository": "a/b/../c"])).repository == nil)
        }

        try await step("a build without a repository cannot check, one with only the site can") {
            let none = updates(settings: MacUpdateSettings(repository: nil, installerTeam: nil)) { _ throws(MacReleaseError) in
                throw .unreachable
            }
            #expect(!none.canCheck)
            let siteOnly = updates(settings: MacUpdateSettings(repository: nil, installerTeam: nil, endpoint: endpoint)) { _ throws(MacReleaseError) in
                throw .unreachable
            }
            #expect(siteOnly.canCheck)
        }

        try await step("the site is asked with what the app runs on, and its answer parses") {
            let asked = Asked()
            let fetch: MacReleaseFetch = { url in
                await asked.add(url)
                return site("0.3.3")
            }
            let settings = MacUpdateSettings(repository: repository, installerTeam: nil, endpoint: endpoint)
            let found = await MacRelease.check(current: "0.3.2", settings: settings, report: report, fetch: fetch)
            let release = try #require(MacRelease.parseSite(site("0.3.3")))
            #expect(found == .available(release))
            #expect(release.version == MacVersion(0, 3, 3))
            #expect(release.page.absoluteString == "\(releases)/tag/v0.3.3")
            #expect(release.installer?.absoluteString == "\(releases)/download/v0.3.3/Outwright-0.3.3.pkg")
            let url = try #require(await asked.urls.first)
            let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(parts.host == "updates.example.org" && parts.path == "/api/mac")
            let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            #expect(query == [
                "version": "0.3.2", "platform": "macos", "os_version": "26.1.0", "arch": "arm64",
                "device": device, "trigger": "automatic"
            ])
        }

        try await step("the site's answer is read as hostile") {
            #expect(MacRelease.parseSite(Data("{}".utf8)) == nil)
            #expect(MacRelease.parseSite(site("0.3.3-rc1")) == nil)
            #expect(MacRelease.parseSite(site("0.3.3", page: "http://github.com/x")) == nil)
            #expect(MacRelease.parseSite(Data(repeating: 0x20, count: 2 << 20)) == nil)
            for foreign in [
                "https://evil.example/Outwright-0.3.3.pkg", "http://github.com/a/b/Outwright-0.3.3.pkg",
                "\(releases)/download/v0.3.3/Outwright-0.3.2.pkg"
            ] {
                let release = try #require(MacRelease.parseSite(site("0.3.3", installer: foreign)))
                #expect(release.installer == nil)
            }
        }

        try await step("a build without the site asks GitHub and reports nothing; a release parses with or without its installer") {
            let asked = Asked()
            let fetch: MacReleaseFetch = { url in
                await asked.add(url)
                return latest("v0.3.0", assets: ["Outwright-0.3.0.pkg", "notes.txt"])
            }
            let settings = MacUpdateSettings(repository: repository, installerTeam: nil)
            let found = await MacRelease.check(current: "0.2.3", settings: settings, report: report, fetch: fetch)
            #expect(await asked.urls.map(\.absoluteString) == ["https://api.github.com/repos/\(repository)/releases/latest"])
            guard case .available(let release) = found else {
                Issue.record("found \(found)")
                return
            }
            #expect(release.version == MacVersion("0.3.0"))
            #expect(release.page.absoluteString == "\(releases)/tag/v0.3.0")
            #expect(release.installer?.lastPathComponent == "Outwright-0.3.0.pkg")
            #expect(await MacRelease.check(current: "0.3.0", repository: repository, fetch: fetch) == .upToDate)
            #expect(await MacRelease.check(current: "0.3.0-abc1234", repository: repository, fetch: fetch) == .upToDate)

            let other = try #require(MacRelease.parse(latest("v0.3.0", assets: ["Outwright-0.2.9.pkg"])))
            #expect(other.installer == nil)
            #expect(MacRelease.parse(latest("v0.3.0-rc1", assets: [])) == nil)
            #expect(MacRelease.parse(Data("not json".utf8)) == nil)
            #expect(MacRelease.parse(Data(repeating: 0x20, count: 2 << 20)) == nil)
        }

        try await step("versions compare as numbers") {
            try #expect(#require(MacVersion("0.10.0")) > #require(MacVersion("0.9.9")))
            #expect(MacVersion("0.3.0-abc") == nil)
            #expect(MacVersion("1.2") == nil)
            #expect(MacVersion("99999999999999999999.0.0") == nil)
            #expect(MacVersion.isRelease("0.3.0"))
            #expect(!MacVersion.isRelease("0.3.0-abc1234"))
        }

        try await step("a check that cannot reach GitHub fails; one that succeeds says what is available and who asked") {
            let offline = updates { _ throws(MacReleaseError) in throw .unreachable }
            await offline.check()
            #expect(offline.phase == .failed)
            // The owner's connection is told as before, and never reported.
            let recorded = RecordedFaults()
            let reported = Faults(sender: recorded)
            let offlineToo = updates(fetch: { _ throws(MacReleaseError) in throw .unreachable }, faults: reported)
            await offlineToo.check()
            #expect(offlineToo.phase == .failed && recorded.faults.isEmpty)
            // Our feed refusing, or answering what is no release, is ours: told once per check, kept
            // apart from the connection, and the owner hears we were told only when the report goes.
            let garbage = updates(fetch: { _ in Data("<html>".utf8) }, faults: reported)
            await garbage.check()
            #expect(garbage.phase == .ourFault(told: true))
            #expect(recorded.faults == [Fault(kind: "mac.update.feed", detail: "unparseable")])
            let missing = updates(fetch: { _ throws(MacReleaseError) in throw .refused(status: 404) }, faults: reported)
            recorded.reaches = false
            await missing.check()
            #expect(missing.phase == .ourFault(told: false))
            #expect(recorded.faults.last == Fault(kind: "mac.update.feed", detail: "HTTP 404"))
            let siteDown = updates(
                settings: MacUpdateSettings(repository: nil, installerTeam: nil, endpoint: endpoint),
                fetch: { _ throws(MacReleaseError) in throw .refused(status: 503) }, faults: reported)
            await siteDown.check()
            #expect(siteDown.phase == .ourFault(told: false))

            // Only the feed's own answer is ours: its host, saying not found, gone or a server fault.
            // The owner's network (a proxy, a rate limit, a portal's redirect) shows the connection text.
            let feed = try #require(URL(string: "https://updates.example.org/api/mac?version=0.2.3"))
            func answer(_ status: Int, from address: String = "https://updates.example.org/api/mac?version=0.2.3")
                -> Result<Data, MacReleaseError>
            {
                let from = URL(string: address) ?? feed
                let response = HTTPURLResponse(url: from, statusCode: status, httpVersion: nil, headerFields: nil)
                do throws(MacReleaseError) {
                    return .success(try MacRelease.answer(Data("x".utf8), response: response, requested: feed))
                } catch { return .failure(error) }
            }
            #expect(answer(200) == .success(Data("x".utf8)))
            for ours in [404, 410, 500, 502, 503, 599] {
                #expect(answer(ours) == .failure(.refused(status: ours)), "HTTP \(ours)")
            }
            for theirs in [301, 400, 401, 403, 407, 408, 429, 511] {
                #expect(answer(theirs) == .failure(.unreachable), "HTTP \(theirs)")
            }
            #expect(answer(404, from: "https://portal.example.net/login") == .failure(.unreachable))
            #expect(answer(200, from: "https://portal.example.net/login") == .failure(.unreachable))
            #expect(answer(500, from: "https://portal.example.net/login") == .failure(.unreachable))

            let asked = Asked()
            let found = updates(settings: MacUpdateSettings(repository: nil, installerTeam: nil, endpoint: endpoint)) { url in
                await asked.add(url)
                return site("0.3.0")
            }
            await found.check(trigger: .automatic)
            await found.check()
            guard case .available(let release) = found.phase else {
                Issue.record("phase \(found.phase)")
                return
            }
            #expect(release.version == MacVersion(0, 3, 0))
            let queries = await asked.urls.map { url in
                Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                    .map { ($0.name, $0.value ?? "") })
            }
            #expect(queries.map { $0["trigger"] } == ["automatic", "clicked"])
            #expect(queries.allSatisfy { $0["version"] == "0.2.3" && $0["os_version"] == "15.7.1" && $0["arch"] == "x86_64" })
            #expect(queries.allSatisfy { $0["device"] == device })
            #expect(Set(report.queryItems.map(\.name)) == ["version", "platform", "os_version", "arch", "device", "trigger"])
        }

        try await step("a check is due once a day while on, on until the owner turns it off, each version offered once") {
            #expect(!MacAutoCheck.isDue(enabled: false, last: nil, now: now))
            #expect(MacAutoCheck.isDue(enabled: true, last: nil, now: now))
            #expect(!MacAutoCheck.isDue(enabled: true, last: now.addingTimeInterval(-23 * 3600), now: now))
            #expect(MacAutoCheck.isDue(enabled: true, last: now.addingTimeInterval(-24 * 3600), now: now))

            let defaults = try #require(UserDefaults(suiteName: "auto-check-\(UUID().uuidString)"))
            #expect(MacAutoCheck.isEnabled(defaults))
            defaults.set(false, forKey: MacAutoCheck.enabledKey)
            #expect(!MacAutoCheck.isEnabled(defaults))
            defaults.set(true, forKey: MacAutoCheck.enabledKey)
            #expect(MacAutoCheck.isEnabled(defaults))

            let release = MacRelease(version: MacVersion(0, 3, 0), page: URL(fileURLWithPath: "/page"), installer: nil)
            #expect(MacAutoCheck.shouldOffer(release, lastOffered: nil))
            #expect(!MacAutoCheck.shouldOffer(release, lastOffered: "0.3.0"))
            #expect(MacAutoCheck.shouldOffer(release, lastOffered: "0.2.3"))
        }

        try await step("nothing starts while a step runs") {
            let busy = updates { _ in latest("v0.3.0", assets: []) }
            busy.phase = .working
            await busy.check()
            busy.askToUninstall()
            await busy.uninstall()
            #expect(busy.phase == .working)
            #expect(busy.isWorking)
        }

        try await step("a cask at the running version is Homebrew, a receipt at it the installer, a cask beside a receipt Homebrew") {
            let apps = "/Applications/Outwright.app"
            let arm = await MacInstallation.detect(
                appPath: apps, version: "0.3.0",
                probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.3.0", "/opt/homebrew/bin/brew"]))
            #expect(arm == .homebrew(brew: URL(fileURLWithPath: "/opt/homebrew/bin/brew")))
            let intel = await MacInstallation.detect(
                appPath: apps, version: "0.3.0",
                probe: probe(files: ["/usr/local/Caskroom/outwright/0.3.0", "/usr/local/bin/brew"]))
            #expect(intel == .homebrew(brew: URL(fileURLWithPath: "/usr/local/bin/brew")))
            #expect(await MacInstallation.detect(appPath: apps, version: "0.3.0", probe: probe(receipt: "0.3.0")) == .installer)
            let both = await MacInstallation.detect(
                appPath: apps, version: "0.3.0",
                probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.3.0", "/opt/homebrew/bin/brew"], receipt: "0.3.0"))
            #expect(both == .homebrew(brew: URL(fileURLWithPath: "/opt/homebrew/bin/brew")))
        }

        try await step("a leftover at another version, a non-release build and an app outside Applications are an own build") {
            let apps = "/Applications/Outwright.app"
            let cask = await MacInstallation.detect(
                appPath: apps, version: "0.3.0", probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.2.3"]))
            #expect(cask == .ownBuild)
            #expect(await MacInstallation.detect(appPath: apps, version: "0.3.0", probe: probe(receipt: "0.2.3")) == .ownBuild)
            let dev = await MacInstallation.detect(
                appPath: apps, version: "0.3.0-abc1234",
                probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.3.0-abc1234"], receipt: "0.3.0-abc1234"))
            #expect(dev == .ownBuild)
            let outside = await MacInstallation.detect(
                appPath: "/Users/ann/dev/outwright/.build/mac/Outwright.app", version: "0.3.0",
                probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.3.0", "/opt/homebrew/bin/brew"], receipt: "0.3.0"))
            #expect(outside == .ownBuild)
            // A cask without its brew is not Homebrew: the receipt still says how it was installed.
            let noBrew = await MacInstallation.detect(
                appPath: apps, version: "0.3.0",
                probe: probe(files: ["/opt/homebrew/Caskroom/outwright/0.3.0"], receipt: "0.3.0"))
            #expect(noBrew == .installer)
        }
    }
}
