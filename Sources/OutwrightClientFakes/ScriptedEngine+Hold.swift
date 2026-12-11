// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
public import OutwrightClient

/// A command held before it answers, so a test sees the client while the command is in flight and
/// lets it answer when it says: never a delay.
extension ScriptedEngine {
    /// Holds the next `times` requests of `command` that `when` picks, before their script runs,
    /// until `release(_:)`.
    public nonisolated func hold(
        _ command: String, times: Int = 1, when: @escaping @Sendable (CommandRequest) -> Bool = { _ in true }
    ) {
        holds.hold(command, times: times, when: when)
    }

    /// Answers once a request of the command is held.
    /// Throws `WaitRanOut` when none is held within the tests' hang guard.
    public nonisolated func whenHeld(_ command: String, fileID: String = #fileID, line: Int = #line) async throws {
        try await waitUntilAsync("a request of \(command) held", fileID: fileID, line: line) {
            self.holds.isHolding(command)
        }
    }

    /// Lets the command's held requests answer, and holds no more of it: for a test's `defer` too.
    public nonisolated func release(_ command: String) {
        holds.release(command)
    }
}

/// The commands held and the requests waiting, under a lock, so a test releases them from `defer`.
final class Holds: @unchecked Sendable {
    private struct Holding {
        var times: Int
        let when: @Sendable (CommandRequest) -> Bool
    }

    private let lock = NSLock()
    private var holding: [String: Holding] = [:]
    private var held: [String: [CheckedContinuation<Void, Never>]] = [:]

    func hold(_ command: String, times: Int, when: @escaping @Sendable (CommandRequest) -> Bool) {
        lock.withLock { holding[command] = Holding(times: times, when: when) }
    }

    func isHolding(_ command: String) -> Bool {
        lock.withLock { !(held[command]?.isEmpty ?? true) }
    }

    func release(_ command: String) {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            holding[command] = nil
            return held.removeValue(forKey: command) ?? []
        }
        for continuation in waiting { continuation.resume() }
    }

    /// Waits while the request is held.
    func holdIfAsked(_ request: CommandRequest) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let holds = lock.withLock { () -> Bool in
                guard var hold = holding[request.command], hold.times > 0, hold.when(request) else { return false }
                hold.times -= 1
                holding[request.command] = hold
                held[request.command, default: []].append(continuation)
                return true
            }
            if !holds { continuation.resume() }
        }
    }
}
