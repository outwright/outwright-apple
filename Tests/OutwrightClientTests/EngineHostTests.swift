// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightClient

@Suite struct EngineHostTests {
    let home = URL(fileURLWithPath: "/tmp/outwright-home/engine", isDirectory: true)
    let build = Data("{\"plan\":\"open\"}".utf8)

    @Test func theHomeIsInTheAppGroupsContainer() throws {
        let found = try EngineHost.home(
            appGroup: "group.example", container: { _ in URL(fileURLWithPath: "/shared", isDirectory: true) },
            applicationSupport: URL(fileURLWithPath: "/support", isDirectory: true))
        #expect(found.path == "/shared/engine")
    }

    @Test func withoutAnAppGroupTheHomeIsTheAppsOwn() throws {
        let found = try EngineHost.home(
            appGroup: nil, container: { _ in URL(fileURLWithPath: "/shared") },
            applicationSupport: URL(fileURLWithPath: "/support", isDirectory: true))
        #expect(found.path == "/support/engine")
        let missing = try EngineHost.home(
            appGroup: "group.example", container: { _ in nil },
            applicationSupport: URL(fileURLWithPath: "/support", isDirectory: true))
        #expect(missing.path == "/support/engine")
    }

    @Test func noPlaceIsNoHome() {
        #expect(throws: EngineHostError.noHome) {
            try EngineHost.home(appGroup: nil, container: { _ in nil }, applicationSupport: nil)
        }
    }

    @Test func theAppStartsTheEngineSyncingAndTheExtensionOpensItOnce() throws {
        let binding = FakeBinding()
        _ = try EngineHost.start(build: build, binding: binding, home: home)
        _ = try EngineHost.once(build: build, binding: binding, home: home)
        let opened = binding.opened.withLock { $0 }
        #expect(opened.map(\.mode) == ["start", "once"])
        #expect(opened.allSatisfy { $0.home == home.path(percentEncoded: false) && $0.build == build })
    }

    @Test func aHomeAnotherEngineHoldsIsRunning() {
        let binding = FakeBinding()
        binding.refusal.withLock { $0 = PlatformCodes.running }
        #expect(throws: EngineHostError.running) { try EngineHost.once(build: build, binding: binding, home: home) }
        binding.refusal.withLock { $0 = "no store" }
        #expect(throws: EngineHostError.start("no store")) {
            try EngineHost.start(build: build, binding: binding, home: home)
        }
    }

    @Test func theGraceReachesTheEngineInMilliseconds() async throws {
        let binding = FakeBinding()
        let host = try EngineHost.start(build: build, binding: binding, home: home)
        try await host.suspend(grace: .milliseconds(2_500))
        try await host.resume()
        #expect(binding.engine.suspensions.withLock { $0 } == [2_500])
        #expect(binding.engine.calls.withLock { $0 } == ["suspend", "resume"])
    }

    @Test func aResumeOnAHomeTakenMeanwhileIsRunning() async throws {
        let binding = FakeBinding()
        let host = try EngineHost.start(build: build, binding: binding, home: home)
        binding.engine.failure.withLock { $0 = PlatformCodes.running }
        await #expect(throws: EngineHostError.running) { try await host.resume() }
        binding.engine.failure.withLock { $0 = "broken" }
        await #expect(throws: EngineHostError.engine("broken")) { try await host.suspend(grace: .zero) }
    }

    @Test func aRefreshRunsUntilItsDeadline() async throws {
        let binding = FakeBinding()
        let host = try EngineHost.once(build: build, binding: binding, home: home)
        let deadline = Date(timeIntervalSince1970: 1_800_000_000.25)
        _ = try await host.refresh(account: "a1", deadline: deadline)
        let refreshed = binding.engine.refreshes.withLock { $0 }
        #expect(refreshed.map(\.account) == ["a1"])
        #expect(refreshed.map(\.deadline) == [1_800_000_000_250])
    }

    @Test func theConnectionIsTheOwnersPipe() async throws {
        let binding = FakeBinding()
        let host = try EngineHost.start(build: build, binding: binding, home: home)
        binding.engine.pipeGiven.reads.withLock { $0 = [Data("answer".utf8)] }
        let connection = try host.connection()
        try await connection.write(Data("ask".utf8))
        #expect(try await connection.read() == Data("answer".utf8))
        await connection.close()
        #expect(binding.engine.pipeGiven.written.withLock { $0 } == [Data("ask".utf8)])
        #expect(binding.engine.pipeGiven.closed.withLock { $0 })
    }

    @Test func aBrokenPipeIsAClosedConnection() async throws {
        let binding = FakeBinding()
        let host = try EngineHost.start(build: build, binding: binding, home: home)
        let connection = try host.connection()
        binding.engine.pipeGiven.fails.withLock { $0 = true }
        await #expect(throws: ClientError.closed) { try await connection.read() }
        await #expect(throws: ClientError.closed) { try await connection.write(Data()) }
    }

    @Test func noPipeIsAnEngineError() throws {
        let binding = FakeBinding()
        let host = try EngineHost.start(build: build, binding: binding, home: home)
        binding.engine.failure.withLock { $0 = "no pipe" }
        #expect(throws: EngineHostError.engine("no pipe")) { try host.connection() }
    }

    @Test func closingStopsTheEngine() throws {
        let binding = FakeBinding()
        let host = try EngineHost.once(build: build, binding: binding, home: home)
        host.close()
        #expect(binding.engine.calls.withLock { $0 } == ["close"])
    }
}
