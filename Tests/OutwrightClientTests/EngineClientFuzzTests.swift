// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

/// The client over a fake held to no engine's contract, as `EngineClientTests` starts it.
private func started(_ engine: ScriptedEngine) async throws -> EngineClient {
    await engine.holdToNoContract()
    let client = EngineClient(connection: engine, name: "test", version: "1")
    _ = try await client.start()
    return client
}

/// Random bytes from the engine, whole or split anywhere: the client reads past them and still runs.
@Suite struct EngineClientFuzzTests {
    @Test func arbitraryBytesNeverTrap() async throws {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let engine = ScriptedEngine()
            let client = try await started(engine)
            let count = Int.random(in: 0...400, using: &rng)
            var bytes = Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &rng) })
            bytes.append(0x0A)
            await engine.sendRaw(bytes)
            #expect(try await client.run(CommandRequest(command: "still")).type == "result")
        }
    }

    @Test func largeArbitraryBytesSplitAnywhereNeverTrap() async throws {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<30 {
            let engine = ScriptedEngine()
            let client = try await started(engine)
            var bytes = Data((0..<Int.random(in: 0...200_000, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            bytes.append(0x0A)
            var at = 0
            while at < bytes.count {
                let piece = min(Int.random(in: 1...65_536, using: &rng), bytes.count - at)
                await engine.sendRaw(bytes.subdata(in: at..<(at + piece)))
                at += piece
            }
            #expect(try await client.run(CommandRequest(command: "still")).type == "result")
        }
    }

    /// A `push` broadcast of any fields and values, or of random bytes, is read or left out, never a trap.
    @Test func aPushBroadcastOfAnyFieldsReadsWithoutTrapping() async throws {
        var rng = SystemRandomNumberGenerator()
        let values = ["true", "null", "0", "\"\"", "\"on\"", "\"failed\"", "\"pending\"", "[]", "{}", "1e999", "\"\\u0000\""]
        let keys = ["id", "state", "code", "other"]
        for _ in 0..<300 {
            let entries = (0..<Int.random(in: 0...4, using: &rng)).map { _ in
                let fields = keys.filter { _ in Bool.random(using: &rng) }
                    .map { "\"\($0)\":\(values.randomElement(using: &rng) ?? "null")" }
                return "{\(fields.joined(separator: ","))}"
            }
            let accounts = Bool.random(using: &rng) ? "[\(entries.joined(separator: ","))]" : (values.randomElement(using: &rng) ?? "null")
            let line = Data("{\"protocol\":1,\"type\":\"push\",\"payload\":{\"accounts\":\(accounts)}}".utf8)
            if let event = try? JSONDecoder().decode(EngineEvent.self, from: line) { _ = event.pushChanges }
        }
        for _ in 0..<200 {
            let bytes = Data((0..<Int.random(in: 0...300, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            if let event = try? JSONDecoder().decode(EngineEvent.self, from: bytes) { _ = event.pushChanges }
        }
    }
}
