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



@Suite struct MacReleaseTests {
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

    @Test func aCheckThatCannotReachGitHubFails() async {
        let failing: MacReleaseFetch = { _ throws(MacReleaseError) in throw .unreachable }
        #expect(await MacRelease.check(current: "0.2.3", repository: repository, fetch: failing) == .failed)
        let garbage: MacReleaseFetch = { _ in Data("<html>".utf8) }
        #expect(await MacRelease.check(current: "0.2.3", repository: repository, fetch: garbage) == .failed)
    }
}
