// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightUI
import Testing

@testable import OutwrightPhone

/// The phone's engine lifecycle on the bound engine: started syncing for the app, opened once for
/// background work.
@Suite struct PhoneEngineTests {
    let home = URL(fileURLWithPath: "/tmp/outwright-home/engine", isDirectory: true)

    @Test func theAppsConnectionStartsTheEngineSyncing() async throws {
        let binding = FakeBinding()
        let engine = EngineLifecycle.phone(build: Data(), home: { home }) { syncing in
            #expect(syncing)
            return binding
        }
        _ = try await engine.connection()
        #expect(binding.opened.withLock { $0.map(\.mode) } == ["start"])
    }

    @Test func backgroundWorkOpensTheEngineOnce() async throws {
        let binding = FakeBinding()
        let engine = EngineLifecycle.phone(build: Data(), home: { home }) { _ in binding }
        try await engine.suspend(grace: .zero)
        guard case .opened(let oneShot) = await engine.oneShot() else {
            Issue.record("the one-shot engine did not open")
            return
        }
        await oneShot.refresh("a1", Date(timeIntervalSince1970: 1))
        await oneShot.close()
        #expect(binding.opened.withLock { $0.map(\.mode) } == ["once"])
        #expect(binding.engine.refreshes.withLock { $0.map(\.account) } == ["a1"])
        #expect(binding.engine.calls.withLock { $0 }.last == "close")
    }

    @Test func noServicesIsAFailure() async {
        let engine = EngineLifecycle.phone(build: Data(), home: { home }, patience: .zero) { _ in nil }
        await #expect(throws: EngineHostFailure.self) { try await engine.connection() }
    }

    @Test func aHeldHomeIsRunning() async {
        let binding = FakeBinding()
        binding.refusal.withLock { $0 = PlatformCodes.running }
        let engine = EngineLifecycle.phone(build: Data(), home: { home }, patience: .zero) { _ in binding }
        await #expect(throws: EngineHostFailure.running) { try await engine.connection() }
    }

    @Test func theAppsEngineIsSuspendedAndResumedAroundTheBackground() async throws {
        let binding = FakeBinding()
        let engine = EngineLifecycle.phone(build: Data(), home: { home }) { _ in binding }
        _ = try await engine.connection()
        try await engine.suspend(grace: .milliseconds(1500))
        try await engine.resume()
        #expect(binding.engine.calls.withLock { $0 } == ["suspend", "resume"])
        #expect(binding.engine.suspensions.withLock { $0 } == [1500])
    }

    @Test func aFailedSuspendOrResumeIsTheLifecyclesFailure() async throws {
        let binding = FakeBinding()
        let engine = EngineLifecycle.phone(build: Data(), home: { home }, patience: .zero) { _ in binding }
        _ = try await engine.connection()
        binding.engine.failure.withLock { $0 = "broken" }
        await #expect(throws: EngineHostFailure.self) { try await engine.suspend(grace: .zero) }
        await #expect(throws: EngineHostFailure.self) { try await engine.resume() }
    }
}
