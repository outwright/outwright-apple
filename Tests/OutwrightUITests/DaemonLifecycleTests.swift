// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Darwin
import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// Counts how often the lifecycle started a daemon, and starts a fake one in `home`.
private actor Starter {
    let home: URL
    private(set) var starts = 0
    private(set) var daemons: [FakeDaemon] = []

    init(home: URL) {
        self.home = home
    }

    func start() throws(EngineHostFailure) {
        starts += 1
        do {
            daemons.append(try FakeDaemon(home: home))
        } catch {
            throw EngineHostFailure(reason: "no socket")
        }
    }

    /// `start` as the lifecycle takes it.
    nonisolated var launch: @Sendable () async throws(EngineHostFailure) -> Void {
        { () async throws(EngineHostFailure) in try await self.start() }
    }

    func stopAll() {
        for daemon in daemons { daemon.stop() }
    }
}

private func freshHome() -> URL {
    URL(fileURLWithPath: "/tmp/ow-lc-\(UUID().uuidString.prefix(8))")
}

@Suite struct DaemonLifecycleTests {
    /// Held (an update or uninstall stopped the daemon), none is started however often it is asked
    /// for; released, the next request starts one.
    @Test func aHeldLifecycleStartsNoDaemon() async throws {
        let starter = Starter(home: freshHome())
        // Released, the daemon started must answer before the patience: the tests' hang guard.
        let lifecycle = DaemonLifecycle(home: starter.home, start: starter.launch, patience: waitLimit)
        await lifecycle.hold(true)
        await #expect(throws: EngineHostFailure.self) { try await lifecycle.connection() }
        #expect(await starter.starts == 0)
        await lifecycle.hold(false)
        _ = try await lifecycle.connection()
        #expect(await starter.starts == 1)
        await starter.stopAll()
    }

    @Test func connectsWithoutStartingWhenADaemonAnswers() async throws {
        let starter = Starter(home: freshHome())
        try await starter.start()
        let lifecycle = DaemonLifecycle(home: starter.home, start: starter.launch)
        let connection = try await lifecycle.connection()
        #expect(await starter.starts == 1)
        await connection.close()
        await starter.stopAll()
    }

    @Test func startsOnceWhenNoneAnswersThenConnects() async throws {
        let starter = Starter(home: freshHome())
        let lifecycle = DaemonLifecycle(home: starter.home, start: starter.launch)
        let connection = try await lifecycle.connection()
        #expect(await starter.starts == 1)
        await connection.close()
        await starter.stopAll()
    }

    @Test func twoRequestsAtOnceStartOnce() async throws {
        let starter = Starter(home: freshHome())
        let lifecycle = DaemonLifecycle(home: starter.home, start: starter.launch)
        async let first = lifecycle.connection()
        async let second = lifecycle.connection()
        let (one, two) = try await (first, second)
        #expect(await starter.starts == 1)
        await one.close()
        await two.close()
        await starter.stopAll()
    }

    @Test func throwsWhenTheDaemonNeverAnswers() async {
        let home = freshHome()
        // A patience already over: the daemon is given up on without waiting any time out.
        let lifecycle = DaemonLifecycle(home: home, start: {}, patience: .zero, retry: .milliseconds(10))
        await #expect(throws: EngineHostFailure.self) { _ = try await lifecycle.connection() }
    }

    @Test func aFailedStartIsTheFailure() async {
        let refusal = EngineHostFailure(reason: "cannot launch")
        let lifecycle = DaemonLifecycle(
            home: freshHome(), start: { () async throws(EngineHostFailure) in throw refusal },
            patience: .seconds(5), retry: .milliseconds(10))
        await #expect(throws: refusal) {
            _ = try await lifecycle.connection()
        }
    }

    @Test func anOverlongHomeFailsWithoutStarting() async {
        let starter = Starter(home: freshHome())
        let home = URL(fileURLWithPath: "/tmp/" + String(repeating: "h", count: 120))
        let lifecycle = DaemonLifecycle(home: home, start: starter.launch)
        await #expect(throws: EngineHostFailure.self) { _ = try await lifecycle.connection() }
        #expect(await starter.starts == 0)
    }

    @Test func reconnectsAfterTheDaemonRestarts() async throws {
        let starter = Starter(home: freshHome())
        let lifecycle = DaemonLifecycle(home: starter.home, start: starter.launch)
        let first = try await lifecycle.connection()
        // The daemon dies: its connection ends and its socket goes.
        await starter.stopAll()
        await #expect(throws: ClientError.closed) { while true { _ = try await first.read() } }
        let second = try await lifecycle.connection()
        #expect(await starter.starts == 2)
        await second.close()
        await starter.stopAll()
    }

    @Test func suspendAndResumeDoNothing() async throws {
        let lifecycle = DaemonLifecycle(home: freshHome(), start: {})
        try await lifecycle.suspend(grace: .seconds(1))
        try await lifecycle.resume()
    }
}
