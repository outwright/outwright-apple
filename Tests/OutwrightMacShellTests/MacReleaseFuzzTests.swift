// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightMacShell

/// The site's and GitHub's answers made of random pieces and bytes: neither reader traps, and a
/// release read keeps only an https page and, if any, the installer of its own version on github.com.
@Suite struct MacReleaseFuzzTests {
    private static let pieces = [
        "{", "}", "\"version\":", "\"url\":", "\"page\":", "\"tag_name\":", "\"html_url\":", "\"assets\":[",
        "]", ",", "\"0.3.3\"", "\"v0.3.3\"", "\"https://github.com/o/r/releases/tag/v0.3.3\"",
        "\"https://github.com/o/r/releases/download/v0.3.3/Outwright-0.3.3.pkg\"", "\"http://evil.example/x\"",
        "null", "\"\"", "\"\\u0000\"", "\"name\":", "\"browser_download_url\":", "\"99999999999.0.0\"", "1e999"
    ]

    @Test func arbitraryAnswersNeverTrap() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<5_000 {
            let count = Int.random(in: 0..<24, using: &generator)
            let text = (0..<count).map { _ in Self.pieces.randomElement(using: &generator) ?? "{" }.joined()
            check(Data(text.utf8))
        }
        for _ in 0..<1_000 {
            let bytes = (0..<Int.random(in: 0..<300, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            check(Data(bytes))
        }
    }

    private func check(_ data: Data) {
        for release in [MacRelease.parseSite(data), MacRelease.parse(data)].compactMap({ $0 }) {
            #expect(release.page.scheme == "https")
            if let installer = release.installer {
                #expect(installer.scheme == "https" && installer.host() == "github.com")
                #expect(installer.lastPathComponent == "Outwright-\(release.version.text).pkg")
            }
        }
    }
}
