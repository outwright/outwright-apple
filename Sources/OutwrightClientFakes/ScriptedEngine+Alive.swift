// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightClient

/// The engine's word that it is at work (#240): every `aliveEvery` on the session of a command
/// that runs, as the engine says it, so a script holding its answer is an engine at work.
extension ScriptedEngine {
    /// The engine's word that it is at work on the session's command (`alive`).
    public static let alive = JSONValue.object(["protocol": .number(1), "type": .string("alive")])

    /// Says no `alive` from now on: a script that never ends is then an engine that stopped, not
    /// one at work, for a test of the client's limit.
    public func saysNoAlive() { aliveEvery = nil }

    /// Says `alive` on the session every `aliveEvery` until cancelled.
    func keepAlive(_ session: String) -> Task<Void, Never>? {
        guard let every = aliveEvery else { return nil }
        return Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: every)
                guard !Task.isCancelled else { return }
                self.emit(Self.alive, session: session)
            }
        }
    }
}
