// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes

/// The client over a scripted engine, started. The engine is held to the Go engine's contract
/// (what `EngineContract` says it has) unless `contract` is false: a test of the client's own
/// framing with commands no engine has.
func started(
    _ engine: ScriptedEngine, contract: Bool = true, ask: EngineClient.AskHandler? = nil
) async throws -> EngineClient {
    if !contract { await engine.holdToNoContract() }
    let client = EngineClient(connection: engine, name: "test", version: "1", ask: ask)
    _ = try await client.start()
    return client
}

/// Notes collected from another task.
final class Notes: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var notes: [String] = []
    func add(_ note: String) { lock.withLock { notes.append(note) } }
    var all: [String] { lock.withLock { notes } }
}
