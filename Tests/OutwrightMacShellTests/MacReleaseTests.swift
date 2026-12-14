// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightMacShell

private let repository = "outwright/outwright-apple"
private let releases = "https://github.com/\(repository)/releases"

/// GitHub's latest release, as releases/latest answers it, with the assets named.
private func latest(_ tag: String, assets: [String]) -> Data {
    let list = assets.map { #"{"name":"\#($0)","browser_download_url":"\#(releases)/download/\#(tag)/\#($0)"}"# }
    let page = "\(releases)/tag/\(tag)"
    let json = #"{"tag_name":"\#(tag)","html_url":"\#(page)","assets":[\#(list.joined(separator: ","))]}"#
    return Data(json.utf8)
}

/// The site's answer to GET /api/mac.
private func site(_ version: String, installer: String? = nil, page: String? = nil) -> Data {
    let url = installer ?? "\(releases)/download/v\(version)/Outwright-\(version).pkg"
    let page = page ?? "\(releases)/tag/v\(version)"
    return Data(#"{"version":"\#(version)","url":"\#(url)","page":"\#(page)"}"#.utf8)
}

private let endpoint = URL(string: "https://updates.example.org/api/mac")
private let report = MacCheckReport(
    appVersion: "0.3.2", system: MacRunningSystem(osVersion: "26.1.0", arch: "arm64"),
    device: "0b6c2d4e-8f10-4a2b-9c3d-5e6f7a8b9c0d", trigger: .automatic)

@Suite struct MacReleaseTests {
    @Test func theSiteIsAskedWithWhatTheAppRunsOn() async throws {
        let asked = Asked()
        let fetch: MacReleaseFetch = { url in
            await asked.add(url)
            return site("0.3.3")
        }
        let settings = MacUpdateSettings(repository: repository, installerTeam: nil, endpoint: endpoint)
        let found = await MacRelease.check(current: "0.3.2", settings: settings, report: report, fetch: fetch)
        let release = try #require(MacRelease.parseSite(site("0.3.3")))
        #expect(found == .available(release))
        let url = try #require(await asked.urls.first)
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.host == "updates.example.org" && parts.path == "/api/mac")
        let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(query == [
            "version": "0.3.2", "platform": "macos", "os_version": "26.1.0", "arch": "arm64",
            "device": "0b6c2d4e-8f10-4a2b-9c3d-5e6f7a8b9c0d", "trigger": "automatic"
        ])
    }

    @Test func aBuildWithoutTheSiteAsksGitHubAndReportsNothing() async {
        let asked = Asked()
        let fetch: MacReleaseFetch = { url in
            await asked.add(url)
            return latest("v0.3.0", assets: [])
        }
        let settings = MacUpdateSettings(repository: repository, installerTeam: nil)
        _ = await MacRelease.check(current: "0.2.3", settings: settings, report: report, fetch: fetch)
        #expect(await asked.urls.map(\.absoluteString) == ["https://api.github.com/repos/\(repository)/releases/latest"])
    }

    @Test func theSitesAnswerParses() throws {
        let release = try #require(MacRelease.parseSite(site("0.3.3")))
        #expect(release.version == MacVersion(0, 3, 3))
        #expect(release.page.absoluteString == "\(releases)/tag/v0.3.3")
        #expect(release.installer?.absoluteString == "\(releases)/download/v0.3.3/Outwright-0.3.3.pkg")
    }

    @Test func theSitesAnswerIsReadAsHostile() throws {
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

    @Test func aReleaseWithItsInstallerParses() throws {
        let release = try #require(MacRelease.parse(latest("v0.3.0", assets: ["Outwright-0.3.0.pkg", "notes.txt"])))
        #expect(release.version == MacVersion("0.3.0"))
        #expect(release.page.absoluteString == "\(releases)/tag/v0.3.0")
        #expect(release.installer?.lastPathComponent == "Outwright-0.3.0.pkg")
    }

    @Test func aReleaseWithoutItsOwnInstallerHasNone() throws {
        let release = try #require(MacRelease.parse(latest("v0.3.0", assets: ["Outwright-0.2.9.pkg"])))
        #expect(release.installer == nil)
    }

    @Test func whatIsNotAPlainReleaseIsNoRelease() {
        #expect(MacRelease.parse(latest("v0.3.0-rc1", assets: [])) == nil)
        #expect(MacRelease.parse(Data("not json".utf8)) == nil)
        #expect(MacRelease.parse(Data(repeating: 0x20, count: 2 << 20)) == nil)
    }

    @Test func versionsCompareAsNumbers() throws {
        #expect(try #require(MacVersion("0.10.0")) > #require(MacVersion("0.9.9")))
        #expect(MacVersion("0.3.0-abc") == nil)
        #expect(MacVersion("1.2") == nil)
        #expect(MacVersion("99999999999999999999.0.0") == nil)
        #expect(MacVersion.isRelease("0.3.0"))
        #expect(!MacVersion.isRelease("0.3.0-abc1234"))
    }

    @Test func theCheckSaysWhatIsAvailable() async throws {
        let answer = latest("v0.3.0", assets: ["Outwright-0.3.0.pkg"])
        let fetch: MacReleaseFetch = { url in
            #expect(url.absoluteString == "https://api.github.com/repos/\(repository)/releases/latest")
            return answer
        }
        let release = try #require(MacRelease.parse(answer))
        let older = await MacRelease.check(current: "0.2.3", repository: repository, fetch: fetch)
        #expect(older == .available(release))
        #expect(await MacRelease.check(current: "0.3.0", repository: repository, fetch: fetch) == .upToDate)
        #expect(await MacRelease.check(current: "0.3.0-abc1234", repository: repository, fetch: fetch) == .upToDate)
    }

    @Test func aReportSaysWhatTheAppRunsOn() {
        let names = report.queryItems.map(\.name)
        #expect(Set(names) == ["version", "platform", "os_version", "arch", "device", "trigger"])
    }

    @Test func aCheckThatCannotReachGitHubFails() async {
        let failing: MacReleaseFetch = { _ throws(MacReleaseError) in throw .unreachable }
        #expect(await MacRelease.check(current: "0.2.3", repository: repository, fetch: failing) == .failed)
        let garbage: MacReleaseFetch = { _ in Data("<html>".utf8) }
        #expect(await MacRelease.check(current: "0.2.3", repository: repository, fetch: garbage) == .failed)
    }
}

/// The addresses a fetch was asked for.
private actor Asked {
    var urls: [URL] = []
    func add(_ url: URL) { urls.append(url) }
}
