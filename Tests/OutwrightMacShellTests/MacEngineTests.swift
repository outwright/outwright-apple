// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightUI
import Testing

@testable import OutwrightMacShell

/// An app bundle in a temporary folder whose helper, `outwrightd`, notes in its home that it ran.
struct FakeBundle {
    let root: URL
    let home: URL
    var started: URL { home.appending(path: "started") }

    init(helper: Bool = true) throws {
        let id = UUID().uuidString.prefix(8)
        root = URL(fileURLWithPath: "/tmp/ow-app-\(id)/Outwright.app", isDirectory: true)
        home = URL(fileURLWithPath: "/tmp/ow-home-\(id)", isDirectory: true)
        let helpers = root.appending(path: "Contents/Helpers", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        guard helper else { return }
        let script = helpers.appending(path: "outwrightd")
        try Data("#!/bin/sh\ntouch \"$OUTWRIGHT_HOME/started\"\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    /// Waits until the helper has started.
    func helperRan(fileID: String = #fileID, line: Int = #line) async throws {
        try await waitUntilAsync("the helper started", fileID: fileID, line: line) {
            FileManager.default.fileExists(atPath: self.started.path)
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
        try? FileManager.default.removeItem(at: home)
    }
}

@Suite struct MacEngineTests {
    @Test func theBundlesDaemonIsLaunchedOnItsHome() async throws {
        let bundle = try FakeBundle()
        defer { bundle.remove() }
        try MacEngine.launch(home: bundle.home, bundle: bundle.root, environment: [:], overrides: false)
        try await bundle.helperRan()
    }

    @Test func withoutAHelperThereIsNothingToLaunch() throws {
        let bundle = try FakeBundle(helper: false)
        defer { bundle.remove() }
        #expect(throws: EngineHostFailure.self) {
            try MacEngine.launch(home: bundle.home, bundle: bundle.root, environment: [:], overrides: false)
        }
    }

    @Test func aDevelopmentBuildLaunchesTheDaemonItsEnvironmentNames() async throws {
        let bundle = try FakeBundle(helper: false)
        let other = try FakeBundle()
        defer {
            bundle.remove()
            other.remove()
        }
        let daemon = other.root.appending(path: "Contents/Helpers/outwrightd").path
        try MacEngine.launch(
            home: bundle.home, bundle: bundle.root, environment: ["OUTWRIGHT_DAEMON": daemon], overrides: true)
        try await bundle.helperRan()
        #expect(throws: EngineHostFailure.self) {
            try MacEngine.launch(
                home: bundle.home, bundle: bundle.root, environment: ["OUTWRIGHT_DAEMON": daemon], overrides: false)
        }
    }

    @Test func noDaemonAnsweringLaunchesOne() async throws {
        let bundle = try FakeBundle()
        defer { bundle.remove() }
        // A patience already up: the daemon launched is not waited for.
        let lifecycle = MacEngine.lifecycle(
            home: bundle.home, bundle: bundle.root, environment: [:], overrides: false, patience: .zero)
        await #expect(throws: EngineHostFailure.self) { try await lifecycle.connection() }
        try await bundle.helperRan()
    }

    @Test func aDaemonAnsweringIsReachedWithoutALaunch() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        let bundle = try FakeBundle()
        defer { bundle.remove() }
        let lifecycle = MacEngine.lifecycle(
            home: daemon.home, bundle: bundle.root, environment: [:], overrides: false, patience: .milliseconds(200))
        async let peer = daemon.accept()
        let connection = try await lifecycle.connection()
        _ = await peer
        await connection.close()
        #expect(!FileManager.default.fileExists(atPath: daemon.home.appending(path: "started").path))
    }

    @Test func theHomeIsTheDaemonsOwn() {
        let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support", isDirectory: true)
        let home = MacEngine.home(environment: ["OUTWRIGHT_HOME": "/tmp/other"], applicationSupport: support, overrides: false)
        #expect(home == DaemonLaunch.home(environment: [:], applicationSupport: support, overrides: false))
        let overridden = MacEngine.home(
            environment: ["OUTWRIGHT_HOME": "/tmp/other"], applicationSupport: support, overrides: true)
        #expect(overridden.path == "/tmp/other")
    }
}
