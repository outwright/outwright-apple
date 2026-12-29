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
    private var held: [String: [Int: CheckedContinuation<Void, Never>]] = [:]
    private var made = 0

    func hold(_ command: String, times: Int, when: @escaping @Sendable (CommandRequest) -> Bool) {
        lock.withLock { holding[command] = Holding(times: times, when: when) }
    }

    func isHolding(_ command: String) -> Bool {
        lock.withLock { !(held[command]?.isEmpty ?? true) }
    }

    func release(_ command: String) {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            holding[command] = nil
            return Array((held.removeValue(forKey: command) ?? [:]).values)
        }
        for continuation in waiting { continuation.resume() }
    }

    /// Waits while the request is held; answers `false` when it was let go because the hold
    /// outlasted `waitLimit` (a test that never released it), so the engine fails the request and
    /// the model awaiting it finishes, and the test fails at its `whenHeld` or `waitUntil` line.
    func holdIfAsked(_ request: CommandRequest) async -> Bool {
        let expired = Expired()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let id = lock.withLock { () -> Int? in
                guard var hold = holding[request.command], hold.times > 0, hold.when(request) else { return nil }
                hold.times -= 1
                holding[request.command] = hold
                made += 1
                held[request.command, default: [:]][made] = continuation
                return made
            }
            guard let id else { continuation.resume(); return }
            Task.detached { [self] in
                try? await Task.sleep(for: waitLimit)
                let late = lock.withLock { held[request.command]?.removeValue(forKey: id) }
                if let late {
                    expired.set()
                    late.resume()
                }
            }
        }
        return !expired.value
    }
}

extension ScriptedEngine {
    /// A hold the test never released: the request fails with `contract_broken` so the model
    /// awaiting it finishes, and the test fails at the held line.
    func abandonHeld(_ command: CommandRequest, id: JSONValue, session: String) {
        notify(session: session, event: Self.error("contract_broken", "\(command.command) was held and never released"))
        reply(id, .object(["stopReason": .string("end_turn")]))
        reportRanOut(WaitRanOut(what: "\(command.command) released", fileID: #fileID, line: #line))
    }
}
