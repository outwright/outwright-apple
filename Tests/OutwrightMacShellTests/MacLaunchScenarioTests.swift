// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AppKit
import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

/// The Mac app at launch: the daemon found or started, the leftovers removed, the Dock's number and
/// the notification ask.
@MainActor
@Suite struct MacLaunchScenarioTests {
    /// Kept for the run: the launch event's handler is the delegate, which the event manager does not hold.
    private static let delegate = MacAppDelegate()

    private actor Badges {
        var shown: [Int] = []
        func add(_ count: Int) { shown.append(count) }
    }

    /// What a notification ask did, in order.
    private final class Steps: Sendable {
        let list = Mutex<[String]>([])
        func add(_ step: String) { list.withLock { $0.append(step) } }
        var all: [String] { list.withLock { $0 } }
    }

    @Test(.scenario) func theDaemonTheLeftoversTheBadgeAndTheAsk() async throws {
        try await step("the bundle's daemon is launched on its home; without a helper nothing is launched") {
            let bundle = try FakeBundle()
            defer { bundle.remove() }
            try MacEngine.launch(home: bundle.home, bundle: bundle.root, environment: [:], overrides: false)
            try await bundle.helperRan()

            let bare = try FakeBundle(helper: false)
            defer { bare.remove() }
            #expect(throws: EngineHostFailure.self) {
                try MacEngine.launch(home: bare.home, bundle: bare.root, environment: [:], overrides: false)
            }
        }

        try await step("a development build launches the daemon its environment names, a shipped one never") {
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

        try await step("no daemon answering launches one, one answering is reached without a launch") {
            let bundle = try FakeBundle()
            defer { bundle.remove() }
            // A patience already up: the daemon launched is not waited for.
            let lifecycle = MacEngine.lifecycle(
                home: bundle.home, bundle: bundle.root, environment: [:], overrides: false, patience: .zero)
            await #expect(throws: EngineHostFailure.self) { try await lifecycle.connection() }
            try await bundle.helperRan()

            let daemon = try FakeDaemon()
            defer { daemon.stop() }
            let quiet = try FakeBundle()
            defer { quiet.remove() }
            let reached = MacEngine.lifecycle(
                home: daemon.home, bundle: quiet.root, environment: [:], overrides: false, patience: waitLimit)
            async let peer = daemon.accept()
            let connection = try await reached.connection()
            _ = await peer
            await connection.close()
            #expect(!FileManager.default.fileExists(atPath: daemon.home.appending(path: "started").path))
        }

        try await step("the home is the daemon's own, an override only in a development build") {
            let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support", isDirectory: true)
            let home = MacEngine.home(environment: ["OUTWRIGHT_HOME": "/tmp/other"], applicationSupport: support, overrides: false)
            #expect(home == DaemonLaunch.home(environment: [:], applicationSupport: support, overrides: false))
            let overridden = MacEngine.home(
                environment: ["OUTWRIGHT_HOME": "/tmp/other"], applicationSupport: support, overrides: true)
            #expect(overridden.path == "/tmp/other")
        }

        try await step("launch removes what an earlier run left") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let old = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
            try Data([1]).write(to: old.appendingPathComponent("earlier.pdf"))
            try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: old.path)
            LaunchCleanup.$folders.withValue([folder]) {
                Self.delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            }
            try await waitUntil("the leftovers removed") { !FileManager.default.fileExists(atPath: old.path) }
        }

        try await step("start shows the unread number on the Dock; none is nothing and a large number is capped") {
            let engine = ScriptedEngine { request, _ in
                request.command == "mail.unread_count"
                    ? [ScriptedEngine.result(.object(["unread": .number(3)]))]
                    : [ScriptedEngine.result()]
            }
            let app = AppModel(client: AppModel.engineClient(engine, name: "outwright-mac"), host: IdleEngineHost())
            app.capabilities = .mac
            let badges = Badges()
            app.setBadge = { await badges.add($0) }
            await MacEngine.start(app)
            try await waitUntilAsync("the Dock's number") { await !badges.shown.isEmpty }
            #expect(await badges.shown == [3])

            #expect(MacDockBadge.label(for: 7) == "7")
            #expect(MacDockBadge.label(for: 0) == nil)
            #expect(MacDockBadge.label(for: -3) == nil)
            #expect(MacDockBadge.label(for: 12_345) == "9999+")
        }

        try await step("a notification already allowed asks nothing; one not yet allowed prompts, then reads the answer") {
            let steps = Steps()
            let allowed = MacNotificationAsk(
                allowed: { steps.add("status"); return true }, prompt: { steps.add("prompt"); return true },
                replan: { steps.add("replan") })
            #expect(await allowed.ask())
            #expect(steps.all == ["status"])

            let later = Steps()
            let answers = Mutex([false, true])
            let ask = MacNotificationAsk(
                allowed: { later.add("status"); return answers.withLock { $0.removeFirst() } },
                prompt: { later.add("prompt"); return true }, replan: { later.add("replan") })
            #expect(await ask.ask())
            // Allowed now: the reminders refused before are handed over again.
            #expect(later.all == ["status", "prompt", "status", "replan"])
        }

        try await step("a refusal is said, and a prompt that could not be shown is a refusal") {
            let steps = Steps()
            let refused = MacNotificationAsk(
                allowed: { steps.add("status"); return false }, prompt: { steps.add("prompt"); return true },
                replan: { steps.add("replan") })
            #expect(await !refused.ask())
            #expect(steps.all == ["status", "prompt", "status"])

            let unshown = Steps()
            let none = MacNotificationAsk(
                allowed: { unshown.add("status"); return false }, prompt: { unshown.add("prompt"); return false },
                replan: { unshown.add("replan") })
            #expect(await !none.ask())
            #expect(unshown.all == ["status", "prompt"])
        }
    }
}
