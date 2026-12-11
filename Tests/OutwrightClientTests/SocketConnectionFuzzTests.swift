// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightClient

/// A generator that repeats from its seed, so a failing run can be run again.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

@Suite struct SocketConnectionFuzzTests {
    /// Reads until the connection ends; the error it ends with.
    private func endOf(_ connection: SocketConnection) async -> ClientError? {
        do {
            while true { _ = try await connection.read() }
        } catch {
            return error
        }
    }

    /// Whatever bytes the daemon writes, the connection hands them on or ends with a typed error,
    /// never a crash. A failure names its seed.
    @Test func arbitraryBytesNeverCrash() async throws {
        var seeds = SystemRandomNumberGenerator()
        for _ in 0..<20 {
            let seed = UInt64.random(in: 0...UInt64.max, using: &seeds)
            var generator = SeededGenerator(seed: seed)
            let daemon = try FakeDaemon()
            defer { daemon.stop() }
            async let accepted = daemon.accept()
            let connection = try await SocketConnection.connect(path: daemon.path, lineLimit: 4096)
            let peer = await accepted
            let size = Int.random(in: 0...20000, using: &generator)
            let bytes = Data((0..<size).map { _ in UInt8.random(in: 0...255, using: &generator) })
            DispatchQueue.global().async { peer.send(bytes); peer.close() }
            let end = await endOf(connection)
            #expect(end == .closed || end == .malformed, "seed \(seed)")
            await connection.close()
        }
    }
}
