// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightClient

/// The app's host of the bound engine, the app's asks for its home and the build's values.
@Suite struct EngineHostScenarioTests {
    let home = URL(fileURLWithPath: "/tmp/outwright-home/engine", isDirectory: true)
    let build = Data("{\"plan\":\"open\"}".utf8)

    @Test(.scenario) func theEngineHostAndItsHome() async throws {
        try await step("the home is in the app group's container, the app's own without a group, none without a place") {
            let support = URL(fileURLWithPath: "/support", isDirectory: true)
            let shared = try EngineHost.home(
                appGroup: "group.example", container: { _ in URL(fileURLWithPath: "/shared", isDirectory: true) },
                applicationSupport: support)
            #expect(shared.path == "/shared/engine")
            let own = try EngineHost.home(appGroup: nil, container: { _ in URL(fileURLWithPath: "/shared") }, applicationSupport: support)
            #expect(own.path == "/support/engine")
            let missing = try EngineHost.home(appGroup: "group.example", container: { _ in nil }, applicationSupport: support)
            #expect(missing.path == "/support/engine")
            #expect(throws: EngineHostError.noHome) {
                try EngineHost.home(appGroup: nil, container: { _ in nil }, applicationSupport: nil)
            }
        }

        try await step("the app starts the engine syncing and the extension opens it once, a home another engine holds is running") {
            let binding = FakeBinding()
            _ = try EngineHost.start(build: build, binding: binding, home: home)
            _ = try EngineHost.once(build: build, binding: binding, home: home)
            let opened = binding.opened.withLock { $0 }
            #expect(opened.map(\.mode) == ["start", "once"])
            #expect(opened.allSatisfy { $0.home == home.path(percentEncoded: false) && $0.build == build })

            binding.refusal.withLock { $0 = PlatformCodes.running }
            #expect(throws: EngineHostError.running) { try EngineHost.once(build: build, binding: binding, home: home) }
            binding.refusal.withLock { $0 = "no store" }
            #expect(throws: EngineHostError.start("no store")) { try EngineHost.start(build: build, binding: binding, home: home) }
        }

        try await step("the grace reaches the engine in milliseconds, a resume on a home taken meanwhile is running") {
            let binding = FakeBinding()
            let host = try EngineHost.start(build: build, binding: binding, home: home)
            try await host.suspend(grace: .milliseconds(2_500))
            try await host.resume()
            #expect(binding.engine.suspensions.withLock { $0 } == [2_500])
            #expect(binding.engine.calls.withLock { $0 } == ["suspend", "resume"])
            binding.engine.failure.withLock { $0 = PlatformCodes.running }
            await #expect(throws: EngineHostError.running) { try await host.resume() }
            binding.engine.failure.withLock { $0 = "broken" }
            await #expect(throws: EngineHostError.engine("broken")) { try await host.suspend(grace: .zero) }
        }

        try await step("a refresh runs until its deadline, closing stops the engine") {
            let binding = FakeBinding()
            let host = try EngineHost.once(build: build, binding: binding, home: home)
            _ = try await host.refresh(account: "a1", deadline: Date(timeIntervalSince1970: 1_800_000_000.25))
            let refreshed = binding.engine.refreshes.withLock { $0 }
            #expect(refreshed.map(\.account) == ["a1"] && refreshed.map(\.deadline) == [1_800_000_000_250])
            host.close()
            #expect(binding.engine.calls.withLock { $0 } == ["close"])
        }

        try await step("the connection is the owner's pipe, a broken pipe is a closed connection, no pipe is an engine error") {
            let binding = FakeBinding()
            let host = try EngineHost.start(build: build, binding: binding, home: home)
            binding.engine.pipeGiven.reads.withLock { $0 = [Data("answer".utf8)] }
            let connection = try host.connection()
            try await connection.write(Data("ask".utf8))
            try #expect(await connection.read() == Data("answer".utf8))
            await connection.close()
            #expect(binding.engine.pipeGiven.written.withLock { $0 } == [Data("ask".utf8)])
            #expect(binding.engine.pipeGiven.closed.withLock { $0 })

            let broken = FakeBinding()
            let other = try EngineHost.start(build: build, binding: broken, home: home)
            let pipe = try other.connection()
            broken.engine.pipeGiven.fails.withLock { $0 = true }
            await #expect(throws: ClientError.closed) { try await pipe.read() }
            await #expect(throws: ClientError.closed) { try await pipe.write(Data()) }

            broken.engine.failure.withLock { $0 = "no pipe" }
            #expect(throws: EngineHostError.engine("no pipe")) { try other.connection() }
        }

        try await step("an ask for the home reaches the watch, a want is seen by another opener, one that died with the app holds nothing") {
            let group = "group.example.\(UUID().uuidString)"
            let heard = Mutex(0)
            let watch = DarwinHomeRequests(appGroup: group).watch { heard.withLock { $0 += 1 } }
            DarwinHomeRequests(appGroup: group).want()
            try await waitUntilAsync("the ask heard") { heard.withLock { $0 } == 1 }
            watch.end()
            watch.end()

            let released = Mutex(0)
            let releaseWatch = DarwinHomeRequests(appGroup: group).watchReleased { released.withLock { $0 += 1 } }
            DarwinHomeRequests(appGroup: group).released()
            try await waitUntilAsync("the release heard") { released.withLock { $0 } == 1 }
            releaseWatch.end()

            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let app = DarwinHomeRequests(appGroup: group, directory: folder)
            let extensionSide = DarwinHomeRequests(appGroup: group, directory: folder)
            #expect(!extensionSide.isWanted())
            app.want()
            #expect(extensionSide.isWanted())
            #expect(extensionSide.isWanted(), "looking leaves nothing locked")
            app.letGo()
            #expect(!extensionSide.isWanted())

            app.want()
            #expect(DarwinHomeRequests(appGroup: group, directory: folder).isWanted())
            app.closeFile()
            #expect(!DarwinHomeRequests(appGroup: group, directory: folder).isWanted(), "a want that died with the app holds nothing")
        }

        try await step("a want made while the extension looks is still held") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let group = "group.example.\(UUID().uuidString)"
            let path = folder.appendingPathComponent("engine.home-wanted").path
            // The extension's look, under way; it ends as the app tries a second time.
            let looking = Mutex(open(path, O_RDWR | O_CREAT, 0o600))
            #expect(looking.withLock { flock($0, LOCK_SH | LOCK_NB) } == 0)
            let tries = Mutex(0)
            let app = DarwinHomeRequests(appGroup: group) {
                tries.withLock { $0 += 1 }
                if tries.withLock({ $0 }) == 2 { _ = looking.withLock { close($0) } }
                return path
            }
            app.want()
            #expect(DarwinHomeRequests(appGroup: group, directory: folder).isWanted())
            app.letGo()
        }

        try await step("the build settings: empty is missing, the relay must be https, every value read, non-string values ignored") {
            let empty = BuildSettings(info: ["OutwrightRelay": "", "OutwrightAppGroup": "$(OUTWRIGHT_APP_GROUP)", "OutwrightOther": "  "])
            #expect(empty.relay == nil && empty.appGroup == nil && empty.value("OutwrightOther") == nil)
            #expect(BuildSettings(info: ["OutwrightRelay": "http://relay.example.org/v1"]).relay == nil)
            #expect(BuildSettings(info: ["OutwrightRelay": "not a url"]).relay == nil)

            let settings = BuildSettings(info: [
                "OutwrightRelay": "https://relay.example.org/v1", "OutwrightAppGroup": "group.org.example.outwright",
                "OutwrightAPNsEnvironment": "development", "OutwrightOther": "x", "NotOurs": "y"
            ])
            #expect(settings.relay == URL(string: "https://relay.example.org/v1"))
            #expect(settings.appGroup == "group.org.example.outwright")
            #expect(settings.value("OutwrightOther") == "x" && settings.value("NotOurs") == nil)

            let odd = BuildSettings(info: ["OutwrightRelay": 42, "OutwrightAppGroup": ["x"]])
            #expect(odd.relay == nil && odd.appGroup == nil)
        }

        try await step("the attest keys service is the build's own, launch hooks are a list of names") {
            let full = BuildSettings(info: ["OutwrightAttestService": "com.example.kept"])
            #expect(full.attestService == "com.example.kept")
            let open = BuildSettings(info: ["OutwrightAttestService": "$(OUTWRIGHT_ATTEST_SERVICE)"])
            #expect(open.attestService == BuildSettings(info: [:]).attestService)
            #expect(open.attestService != full.attestService && !open.attestService.isEmpty)

            #expect(BuildSettings(info: [:]).launchHooks.isEmpty)
            #expect(BuildSettings(info: ["OutwrightLaunchHooks": "$(OUTWRIGHT_LAUNCH_HOOKS)"]).launchHooks.isEmpty)
            #expect(BuildSettings(info: ["OutwrightLaunchHooks": "A, B ,,C"]).launchHooks == ["A", "B", "C"])
        }
    }
}
