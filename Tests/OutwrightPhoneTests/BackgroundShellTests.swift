// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import OutwrightUI
import Testing

@testable import OutwrightPhone

/// iOS's refresh scheduler, recording what it was asked.
final class FakeScheduler: RefreshScheduling, @unchecked Sendable {
    var cancelled: [String] = []
    var submitted: [(identifier: String, earliest: Date)] = []

    func cancel(_ identifier: String) { cancelled.append(identifier) }

    func submit(_ identifier: String, earliest: Date) { submitted.append((identifier, earliest)) }
}

/// UIKit's background task as the grace sees it.
@MainActor
final class FakeGraceTasks: GraceTasks {
    var remaining: TimeInterval
    var grants: Bool
    var began = 0
    var ended = 0
    var expiry: (@MainActor () -> Void)?

    init(remaining: TimeInterval, grants: Bool = true) {
        self.remaining = remaining
        self.grants = grants
    }

    func begin(expired: @escaping @MainActor () -> Void) -> Bool {
        began += 1
        expiry = expired
        return grants
    }

    func end() { ended += 1 }
}

/// Defaults of a suite of their own, removed afterwards.
func scratchDefaults() -> UserDefaults {
    let name = "phone-tests-\(UUID().uuidString)"
    return UserDefaults(suiteName: name) ?? .standard
}

@Suite struct BackgroundRefreshScheduleTests {
    @Test func theNextRefreshIsAskedForAQuarterOfAnHourOn() {
        let scheduler = FakeScheduler()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        BackgroundRefresh.schedule(on: scheduler, defaults: scratchDefaults(), now: now)
        #expect(scheduler.submitted.map(\.identifier) == [BackgroundRefresh.identifier])
        #expect(scheduler.submitted.first?.earliest == now.addingTimeInterval(BackgroundRefresh.interval))
        #expect(scheduler.cancelled.isEmpty)
    }

    @Test func turnedOffTheRefreshAskedForIsCancelled() {
        let scheduler = FakeScheduler()
        let defaults = scratchDefaults()
        defaults.set(false, forKey: SettingsKeys.backgroundRefresh)
        BackgroundRefresh.schedule(on: scheduler, defaults: defaults, now: Date())
        #expect(scheduler.submitted.isEmpty)
        #expect(scheduler.cancelled == [BackgroundRefresh.identifier])
        #expect(!BackgroundRefresh.isOn(defaults))
    }

    @Test func refreshIsOnUntilTurnedOff() {
        #expect(BackgroundRefresh.isOn(scratchDefaults()))
    }
}

@MainActor
@Suite struct EngineGraceTests {
    /// What the engine was given, and a way to end its suspension.
    @MainActor
    final class Suspension {
        var given: [Duration] = []
        var finish: CheckedContinuation<Void, Never>?
        /// Whether the engine let every file go.
        var letGo = true

        func suspend(_ grace: Duration) -> Task<Bool, Never> {
            given.append(grace)
            return Task { @MainActor in
                await withCheckedContinuation { self.finish = $0 }
                return self.letGo
            }
        }
    }

    @Test func theGraceIsWhatIOSGivesLessAMoment() async {
        let tasks = FakeGraceTasks(remaining: 10)
        let suspension = Suspension()
        EngineGrace.suspendEngine(tasks: tasks, suspend: suspension.suspend)
        #expect(suspension.given == [.seconds(7)])
    }

    @Test func theGraceIsCappedWhileTheAppIsInFront() {
        let tasks = FakeGraceTasks(remaining: .greatestFiniteMagnitude)
        let suspension = Suspension()
        EngineGrace.suspendEngine(tasks: tasks, suspend: suspension.suspend)
        #expect(suspension.given == [AppModel.engineGrace])
    }

    @Test func noTaskSuspendsAtOnce() {
        let tasks = FakeGraceTasks(remaining: 30, grants: false)
        let suspension = Suspension()
        EngineGrace.suspendEngine(tasks: tasks, suspend: suspension.suspend)
        #expect(suspension.given == [.zero])
    }

    @Test func theTaskEndsOnceTheEngineIsSuspended() async throws {
        let tasks = FakeGraceTasks(remaining: 30)
        let suspension = Suspension()
        let watching = EngineGrace.suspendEngine(tasks: tasks, suspend: suspension.suspend)
        try await waitUntil { suspension.finish != nil }
        #expect(tasks.ended == 0)
        suspension.finish?.resume()
        _ = try await finished(watching, "the suspension watched to its end")
        #expect(tasks.ended == 1)
    }

    /// A suspension that could not let a file go (work outliving its cancel still holds a store
    /// connection) keeps the task until its time is up: the connection is let go as that work ends,
    /// and iOS suspends the app only once the task has ended (#247).
    @Test func aSuspensionStillHoldingAFileKeepsTheTaskUntilItsTime() async throws {
        let tasks = FakeGraceTasks(remaining: 30)
        let suspension = Suspension()
        suspension.letGo = false
        let watching = EngineGrace.suspendEngine(tasks: tasks, suspend: suspension.suspend)
        try await waitUntil { suspension.finish != nil }
        suspension.finish?.resume()
        _ = try await finished(watching, "the suspension watched to its end")
        #expect(tasks.ended == 0)
        tasks.expiry?()
        #expect(tasks.ended == 1)
    }

    @Test func theTaskEndsOnceWhenItsTimeRunsOut() async throws {
        let tasks = FakeGraceTasks(remaining: 30)
        let suspension = Suspension()
        let watching = EngineGrace.suspendEngine(tasks: tasks, suspend: suspension.suspend)
        tasks.expiry?()
        #expect(tasks.ended == 1)
        try await waitUntil { suspension.finish != nil }
        suspension.finish?.resume()
        _ = try await finished(watching, "the suspension watched to its end")
        #expect(tasks.ended == 1)
    }
}

@Suite struct NetworkChangesTests {
    /// Whether each network in turn was a change.
    func changes(_ networks: [(String, Bool)]) -> [Bool] {
        var changes = NetworkChanges()
        return networks.map { changes.changed(signature: $0.0, usable: $0.1) }
    }

    @Test func theFirstNetworkIsNoChange() {
        #expect(changes([("en0,192.168.1.1", true)]) == [false])
    }

    @Test func anotherNetworkIsAChange() {
        #expect(changes([("en0,192.168.1.1", true), ("pdp_ip0", true), ("pdp_ip0", true)]) == [false, true, false])
    }

    @Test func anotherWiFiOnTheSameInterfaceIsAChange() {
        let home = NetworkChanges.signature(interfaces: ["en0"], gateways: ["192.168.1.1"])
        let cafe = NetworkChanges.signature(interfaces: ["en0"], gateways: ["10.0.0.1"])
        #expect(changes([(home, true), (cafe, true), (cafe, true)]) == [false, true, false])
    }

    @Test func losingTheNetworkIsNoChangeAndComingBackIs() {
        #expect(changes([("en0,192.168.1.1", true), ("", false), ("en0,192.168.1.1", true)]) == [false, false, true])
    }
}
