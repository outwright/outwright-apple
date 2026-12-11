// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

private let support = URL(fileURLWithPath: "/Users/owner/Library/Application Support")

@Suite struct MacAppFolderTests {
    /// The app's own folder is never the daemon's home, the default one or a development override.
    @Test func theAppsFolderIsNeverTheDaemonsHome() throws {
        let folder = try #require(MacAppFolder.url(applicationSupport: support, bundleIdentifier: "org.example.outwright"))
        #expect(folder.path == "/Users/owner/Library/Application Support/org.example.outwright")
        let home = DaemonLaunch.home(environment: [:], applicationSupport: support, overrides: true)
        #expect(folder.path != home.path)
        for override in ["/tmp/ow", ""] {
            let moved = DaemonLaunch.home(
                environment: ["OUTWRIGHT_HOME": override], applicationSupport: support, overrides: true)
            #expect(folder.path != moved.path)
        }
        // The folder takes no part in the daemon's home variable: it is the same whatever it names.
        #expect(MacAppFolder.url(applicationSupport: support, bundleIdentifier: "org.example.outwright") == folder)
    }

    /// A bundle identifier that is empty, the daemon's folder name or a path gives no folder at all
    /// (the statistics are then off), never one outside Application Support, on the daemon's home or
    /// under another app's name.
    @Test func hostileBundleIdentifiersGiveNoFolder() {
        for id in ["", "Outwright", "outwright", "..", "../x", "a/b", ".", "a\u{0}b"] {
            #expect(MacAppFolder.url(applicationSupport: support, bundleIdentifier: id) == nil)
            #expect(MacAppFolder.make(applicationSupport: support, bundleIdentifier: id) == nil)
        }
    }

    @Test func theFolderIsMadeOwnerOnly() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = try #require(MacAppFolder.make(applicationSupport: base, bundleIdentifier: "app.example.mac"))
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }
}
