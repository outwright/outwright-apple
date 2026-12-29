// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightUI
import Synchronization
import Testing

@testable import OutwrightPhone

/// The phone's engine lifecycle on the bound engine, and where the phone can push.
@Suite struct PhoneEngineScenarioTests {
    let home = URL(fileURLWithPath: "/tmp/outwright-home/engine", isDirectory: true)

    @Test(.scenario) func theEngineFromStartToTheBackgroundAndPush() async throws {
        let binding = FakeBinding()

        try await step("the app's connection starts the engine syncing and background work opens it once") {
            let asked = Mutex<[Bool]>([])
            let app = EngineLifecycle.phone(build: Data(), home: { home }) { syncing in
                asked.withLock { $0.append(syncing) }
                return binding
            }
            _ = try await app.connection()
            #expect(asked.withLock { $0 } == [true])
            #expect(binding.opened.withLock { $0.map(\.mode) } == ["start"])

            let background = EngineLifecycle.phone(build: Data(), home: { home }) { _ in binding }
            try await background.suspend(grace: .zero)
            guard case .opened(let oneShot) = await background.oneShot() else {
                Issue.record("the one-shot engine did not open")
                return
            }
            try await oneShot.refresh("a1", Date(timeIntervalSince1970: 1))
            await oneShot.close()
            #expect(binding.opened.withLock { $0.map(\.mode) } == ["start", "once"])
            #expect(binding.engine.refreshes.withLock { $0.map(\.account) } == ["a1"])
            #expect(binding.engine.calls.withLock { $0 }.last == "close")
        }

        try await step("a failed refresh says its cause, no services and a held home are failures") {
            let engine = EngineLifecycle.phone(build: Data(), home: { home }) { _ in binding }
            try await engine.suspend(grace: .zero)
            guard case .opened(let oneShot) = await engine.oneShot() else {
                Issue.record("the one-shot engine did not open")
                return
            }
            binding.engine.failure.withLock { $0 = "store_locked" }
            await #expect(throws: PlatformError(text: "engine: store_locked")) {
                try await oneShot.refresh("a1", Date(timeIntervalSince1970: 1))
            }
            binding.engine.failure.withLock { $0 = nil }
            await oneShot.close()

            let none = EngineLifecycle.phone(build: Data(), home: { home }, patience: .zero) { _ in nil }
            await #expect(throws: EngineHostFailure.self) { try await none.connection() }

            let held = FakeBinding()
            held.refusal.withLock { $0 = PlatformCodes.running }
            let taken = EngineLifecycle.phone(build: Data(), home: { home }, patience: .zero) { _ in held }
            await #expect(throws: EngineHostFailure.running) { try await taken.connection() }
        }

        try await step("the app's engine is suspended and resumed around the background; a failure is the lifecycle's") {
            let own = FakeBinding()
            let engine = EngineLifecycle.phone(build: Data(), home: { home }, patience: .zero) { _ in own }
            _ = try await engine.connection()
            try await engine.suspend(grace: .milliseconds(1500))
            try await engine.resume()
            #expect(own.engine.calls.withLock { $0 } == ["suspend", "resume"])
            #expect(own.engine.suspensions.withLock { $0 } == [1500])

            own.engine.failure.withLock { $0 = "broken" }
            await #expect(throws: EngineHostFailure.self) { try await engine.suspend(grace: .zero) }
            await #expect(throws: EngineHostFailure.self) { try await engine.resume() }
        }

        try await step("push needs a relay and an app group; the relay's wake names a subscription") {
            let relay = URL(string: "https://relay.example.org/v1")
            let container = URL(fileURLWithPath: "/tmp/group")
            await MainActor.run {
                #expect(PhonePush.support(relay: relay, container: container, ask: { true }, register: {}) != nil)
                #expect(PhonePush.support(relay: nil, container: container, ask: { true }, register: {}) == nil)
                #expect(PhonePush.support(relay: relay, container: nil, ask: { true }, register: {}) == nil)
            }
            #expect(PhonePush.isWake(["w": "sub-1"]))
            #expect(PhonePush.isWake(["w": String(repeating: "x", count: 128)]))
            for refused: [String: Any] in [[:], ["w": ""], ["w": 42], ["w": String(repeating: "x", count: 129)]] {
                #expect(!PhonePush.isWake(refused))
            }
        }

        try await step("no app group has no container, and none is asked for") {
            let asked = Mutex<[String]>([])
            let none = PushPlaces.container(appGroup: nil) { group in
                asked.withLock { $0.append(group) }
                return URL(fileURLWithPath: "/x")
            }
            #expect(none == nil)
            #expect(asked.withLock { $0 }.isEmpty)
            let found = PushPlaces.container(appGroup: "group.example") { _ in URL(fileURLWithPath: "/shared") }
            #expect(found == URL(fileURLWithPath: "/shared"))
        }
    }
}
