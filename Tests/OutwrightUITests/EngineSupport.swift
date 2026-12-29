// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes

@testable import OutwrightUI

/// An engine host in memory: it counts the lifecycle calls and hands out the connections it is
/// given, one per call, as the engine's owner pipe. Given the engine, it suspends it as the Go
/// engine is: its commands held until the resume, its broadcasts still going out.
actor FakeEngineHost: EngineHosting {
    private(set) var resumes = 0
    private(set) var suspends: [Duration] = []
    private(set) var connectionsGiven = 0
    /// The lifecycle calls in order: "suspend", "resume".
    private(set) var calls: [String] = []
    private var connections: [any EngineConnection]
    private let engine: ScriptedEngine?
    /// What a resume does before the engine is resumed (a test's clock moved on: the time it takes).
    private let resuming: @Sendable () async -> Void
    /// Whether a suspension says work still held a file.
    private let suspendFails: Bool
    /// A gate the suspension waits at until the test opens it.
    private let suspendGate: TestGate?

    init(
        connections: [any EngineConnection] = [], engine: ScriptedEngine? = nil,
        resuming: @escaping @Sendable () async -> Void = {}, suspendFails: Bool = false,
        suspendGate: TestGate? = nil
    ) {
        self.suspendGate = suspendGate
        self.connections = connections
        self.engine = engine
        self.resuming = resuming
        self.suspendFails = suspendFails
    }

    func connection() throws(EngineHostFailure) -> any EngineConnection {
        guard !connections.isEmpty else { throw EngineHostFailure(reason: "no engine") }
        connectionsGiven += 1
        return connections.removeFirst()
    }

    func suspend(grace: Duration) async throws(EngineHostFailure) {
        suspends.append(grace)
        calls.append("suspend")
        await suspendGate?.wait()
        await engine?.suspend()
        if suspendFails { throw EngineHostFailure(reason: "still busy") }
    }

    func resume() async throws(EngineHostFailure) {
        resumes += 1
        calls.append("resume")
        await resuming()
        await engine?.resume()
    }
}

/// A clock that moves only when the test moves it: the time a grace is counted in.
@MainActor final class HandClock {
    // swiftlint:disable:next no_test_clock - a clock the test moves by hand starts from a real instant
    private(set) var now = ContinuousClock.now

    func advance(by time: Duration) {
        now = now.advanced(by: time)
    }
}

extension AppModel {
    /// The app on a scripted engine that has not started.
    convenience init() {
        self.init(client: AppModel.engineClient(ScriptedEngine()), host: FakeEngineHost())
    }
}

/// What `work` ended with, waited for within the tests' hang guard: work that should end at once
/// but hangs (a broken guard leaves it waiting on a held fake) fails the test instead of holding it.
@MainActor func ended<Value: Sendable>(
    _ what: String, fileID: String = #fileID, line: Int = #line,
    _ work: @escaping @MainActor () async throws -> Value
) async throws -> Result<Value, any Error> {
    let outcome = Outcome<Value>()
    Task { @MainActor in
        do { outcome.value = .success(try await work()) } catch { outcome.value = .failure(error) }
    }
    var ended: Result<Value, any Error>?
    try await waitUntil(what, fileID: fileID, line: line) {
        ended = outcome.value
        return ended != nil
    }
    return ended ?? .failure(CancellationError())
}

@MainActor private final class Outcome<Value> {
    var value: Result<Value, any Error>?
}
