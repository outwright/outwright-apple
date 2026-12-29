// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import OutwrightUI
import Testing

@testable import OutwrightPhone

/// What the engine was given for its suspension, and the gate that ends it.
@MainActor
private final class Suspension {
    var given: [Duration] = []
    let ending = TestGate()
    /// Whether the engine let every file go.
    var letGo = true

    func suspend(_ grace: Duration) -> Task<Bool, Never> {
        given.append(grace)
        return Task { @MainActor in
            await self.ending.wait()
            return self.letGo
        }
    }
}

/// The phone's background refresh schedule, the grace given to the engine and the network changes.
@MainActor
@Suite struct BackgroundShellScenarioTests {
    @Test(.scenario) func theRefreshTheGraceAndTheNetwork() async throws {
        try await step("the refresh is on until turned off, and asked for a quarter of an hour on") {
            let scheduler = FakeScheduler()
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let defaults = scratchDefaults()
            #expect(BackgroundRefresh.isOn(defaults))
            BackgroundRefresh.schedule(on: scheduler, defaults: defaults, now: now)
            #expect(scheduler.submitted.map(\.identifier) == [BackgroundRefresh.identifier])
            #expect(scheduler.submitted.first?.earliest == now.addingTimeInterval(BackgroundRefresh.interval))
            #expect(scheduler.cancelled.isEmpty)
        }

        try await step("turned off, the refresh asked for is cancelled") {
            let scheduler = FakeScheduler()
            let defaults = scratchDefaults()
            defaults.set(false, forKey: SettingsKeys.backgroundRefresh)
            BackgroundRefresh.schedule(on: scheduler, defaults: defaults, now: Date())
            #expect(scheduler.submitted.isEmpty)
            #expect(scheduler.cancelled == [BackgroundRefresh.identifier])
            #expect(!BackgroundRefresh.isOn(defaults))
        }

        try await step("a refresh iOS refuses is noted in the log with its cause") {
            let folder = PhoneLogFolder()
            defer { folder.remove() }
            let scheduler = FakeScheduler()
            scheduler.refusal = PlatformError(text: "BGTaskSchedulerErrorDomain 1")
            BackgroundRefresh.schedule(on: scheduler, defaults: scratchDefaults(), now: Date(), log: folder.log)
            #expect(folder.entries().map { $0?.cause } == ["BGTaskSchedulerErrorDomain 1"])
        }

        try await step("a refresh refused for a missing permission, and an app group with no container, are our build's faults, reported") {
            let recorded = RecordedFaults()
            let faults = Faults(sender: recorded)
            let scheduler = FakeScheduler()
            scheduler.refusal = PlatformError(text: "BGTaskSchedulerErrorDomain 1", isBuildFault: true)
            BackgroundRefresh.schedule(on: scheduler, defaults: scratchDefaults(), now: Date(), faults: faults)
            #expect(recorded.faults.map(\.kind) == ["build.entitlement"])
            // A refusal that is the system's own (no permission from the owner, say) is not ours.
            scheduler.refusal = PlatformError(text: "BGTaskSchedulerErrorDomain 2")
            BackgroundRefresh.schedule(on: scheduler, defaults: scratchDefaults(), now: Date(), faults: faults)
            #expect(recorded.faults.count == 1)

            let group = "group.example"
            PushPlaces.reportMissing(appGroup: nil, lookup: { _ in nil }, faults: faults)
            PushPlaces.reportMissing(appGroup: group, lookup: { _ in URL(fileURLWithPath: "/shared") }, faults: faults)
            #expect(recorded.faults.count == 1, "no group asked for, or one with its container, is no fault")
            PushPlaces.reportMissing(appGroup: group, lookup: { _ in nil }, faults: faults)
            #expect(recorded.faults.map(\.kind) == ["build.entitlement", "build.entitlement"])
        }

        try await step("a fault reported before the build's sender comes is held, counts as told, and goes when it comes") {
            let faults = Faults(senderComing: true)
            let scheduler = FakeScheduler()
            scheduler.refusal = PlatformError(text: "BGTaskSchedulerErrorDomain 1", isBuildFault: true)
            BackgroundRefresh.schedule(on: scheduler, defaults: scratchDefaults(), now: Date(), faults: faults)
            let told = Task { await faults.goes("build.entitlement") }
            #expect(faults.report(Fault(kind: "build.other", detail: "")), "reported before the sender: told")
            let recorded = RecordedFaults()
            faults.sender = recorded
            #expect(recorded.faults.map(\.kind) == ["build.entitlement", "build.other"])
            #expect(await told.value, "a screen is answered when the sender is there")
        }

        try await step("the grace is what iOS gives less a moment, capped in front, none at once") {
            var suspension = Suspension()
            EngineGrace.suspendEngine(tasks: FakeGraceTasks(remaining: 10), suspend: suspension.suspend)
            #expect(suspension.given == [.seconds(7)])
            suspension.ending.open()

            suspension = Suspension()
            EngineGrace.suspendEngine(
                tasks: FakeGraceTasks(remaining: .greatestFiniteMagnitude), suspend: suspension.suspend)
            #expect(suspension.given == [AppModel.engineGrace])
            suspension.ending.open()

            suspension = Suspension()
            EngineGrace.suspendEngine(tasks: FakeGraceTasks(remaining: 30, grants: false), suspend: suspension.suspend)
            #expect(suspension.given == [.zero])
            suspension.ending.open()
        }

        try await step("the task ends once the engine is suspended") {
            let tasks = FakeGraceTasks(remaining: 30)
            let suspension = Suspension()
            let watching = EngineGrace.suspendEngine(tasks: tasks, suspend: suspension.suspend)
            try await waitUntil("the suspension begun") { suspension.ending.arrived > 0 }
            #expect(tasks.ended == 0)
            suspension.ending.open()
            _ = try await finished(watching, "the suspension watched to its end")
            #expect(tasks.ended == 1)
        }

        try await step("a suspension still holding a file keeps the task until its time (#247)") {
            let tasks = FakeGraceTasks(remaining: 30)
            let suspension = Suspension()
            suspension.letGo = false
            let watching = EngineGrace.suspendEngine(tasks: tasks, suspend: suspension.suspend)
            suspension.ending.open()
            _ = try await finished(watching, "the suspension watched to its end")
            #expect(tasks.ended == 0)
            tasks.expiry?()
            #expect(tasks.ended == 1)
        }

        try await step("the task ends once when its time runs out first") {
            let tasks = FakeGraceTasks(remaining: 30)
            let suspension = Suspension()
            let watching = EngineGrace.suspendEngine(tasks: tasks, suspend: suspension.suspend)
            tasks.expiry?()
            #expect(tasks.ended == 1)
            suspension.ending.open()
            _ = try await finished(watching, "the suspension watched to its end")
            #expect(tasks.ended == 1)
        }

        try await step("the network: the first is no change, another is, losing it is not and coming back is") {
            func changes(_ networks: [(String, Bool)]) -> [Bool] {
                var changes = NetworkChanges()
                return networks.map { changes.changed(signature: $0.0, usable: $0.1) }
            }
            #expect(changes([("en0,192.168.1.1", true), ("pdp_ip0", true), ("pdp_ip0", true)]) == [false, true, false])
            let home = NetworkChanges.signature(interfaces: ["en0"], gateways: ["192.168.1.1"])
            let cafe = NetworkChanges.signature(interfaces: ["en0"], gateways: ["10.0.0.1"])
            #expect(changes([(home, true), (cafe, true), (cafe, true)]) == [false, true, false])
            #expect(changes([(home, true), ("", false), (home, true)]) == [false, false, true])
        }
    }
}
