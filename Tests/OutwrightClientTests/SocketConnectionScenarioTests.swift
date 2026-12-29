// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Darwin
import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightClient

/// A count several threads add to.
private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func add() {
        lock.withLock { count += 1 }
    }
}

/// The app's connection to the daemon over its socket: what it reads and writes, what it refuses,
/// and what a daemon that outruns or stops reading does to it.
@Suite struct SocketConnectionScenarioTests {
    /// Reads until `count` bytes have come.
    private func readBytes(_ connection: SocketConnection, _ count: Int) async throws -> Data {
        var got = Data()
        while got.count < count { got.append(try await connection.read()) }
        return got
    }

    /// Reads until the connection ends; the error it ends with.
    private func endOf(_ connection: SocketConnection) async -> ClientError? {
        do {
            while true { _ = try await connection.read() }
        } catch {
            return error
        }
    }

    @Test(.scenario) func theConnectionToTheDaemon() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }

        try await step("connect: the daemon accepts, the bytes it writes are read and the bytes written reach it") {
            async let accepted = daemon.accept()
            let connection = try await SocketConnection.connect(path: daemon.path)
            let peer = await accepted
            peer.send(Data("hello\n".utf8))
            try #expect(await readBytes(connection, 6) == Data("hello\n".utf8))
            try await connection.write(Data("back\n".utf8))
            #expect(peer.receive(5) == Data("back\n".utf8))
            await connection.close()
        }

        try await step("the daemon ending ends the read, and close ends a pending read") {
            async let accepted = daemon.accept()
            let connection = try await SocketConnection.connect(path: daemon.path)
            await accepted.close()
            await #expect(throws: ClientError.closed) { _ = try await connection.read() }

            async let second = daemon.accept()
            let other = try await SocketConnection.connect(path: daemon.path)
            _ = await second
            let pending = Task { () -> ClientError? in
                do { _ = try await other.read(); return nil } catch { return error as? ClientError }
            }
            try await waitUntilAsync("the read waiting") { other.hasWaitingRead }
            await other.close()
            try #expect(await finished(pending, "the pending read").get() == .closed)
        }

        try await step("no socket and an overlong home are refused, one just within is accepted") {
            let none = URL(fileURLWithPath: "/tmp/ow-none-\(UUID().uuidString.prefix(8))")
            let path = try DaemonSocket.path(home: none)
            await #expect(throws: ClientError.closed) { _ = try await SocketConnection.connect(path: path) }

            let long = URL(fileURLWithPath: "/tmp/" + String(repeating: "h", count: 120))
            #expect(throws: ClientError.malformed) { _ = try DaemonSocket.path(home: long) }
            let wide = URL(fileURLWithPath: "/" + String(repeating: "ö", count: 60))
            #expect(throws: ClientError.malformed) { _ = try DaemonSocket.path(home: wide) }
            let tail = "/daemon.sock"
            let home = "/" + String(repeating: "h", count: 103 - tail.utf8.count - 1)
            try #expect(DaemonSocket.path(home: URL(fileURLWithPath: home)) == home + tail)
        }

        try await step("lines within the limit pass, an oversize line, in one chunk or across chunks, ends malformed") {
            async let accepted = daemon.accept()
            let connection = try await SocketConnection.connect(path: daemon.path, lineLimit: 1024)
            let peer = await accepted
            peer.send(Data((String(repeating: "a", count: 1000) + "\n").utf8))
            peer.send(Data((String(repeating: "b", count: 1000) + "\n").utf8))
            peer.send(Data((String(repeating: "c", count: 600)).utf8))
            peer.send(Data((String(repeating: "c", count: 400) + "\n").utf8))
            try #expect(await readBytes(connection, 3003).count == 3003)
            peer.send(Data((String(repeating: "a", count: 2000) + "\n").utf8))
            #expect(await endOf(connection) == .malformed)
            await connection.close()

            async let secondAccepted = daemon.accept()
            let across = try await SocketConnection.connect(path: daemon.path, lineLimit: 1024)
            let other = await secondAccepted
            other.send(Data(repeating: 0x61, count: 600))
            try #expect(await readBytes(across, 600).count == 600)
            other.send(Data((String(repeating: "a", count: 600) + "\n").utf8))
            #expect(await endOf(across) == .malformed)

            async let thirdAccepted = daemon.accept()
            let unended = try await SocketConnection.connect(path: daemon.path, lineLimit: 1024)
            let third = await thirdAccepted
            DispatchQueue.global().async { third.send(Data(repeating: 0x61, count: 8192)) }
            #expect(await endOf(unended) == .malformed)
        }

        try await step("a second read at once fails and the first still answers") {
            async let accepted = daemon.accept()
            let connection = try await SocketConnection.connect(path: daemon.path)
            let peer = await accepted
            let first = Task { try await connection.read() }
            try await waitUntilAsync("the first read waiting") { connection.hasWaitingRead }
            let second = Task { try await connection.read() }
            let refused = try await finished(second, "the second read")
            #expect(throws: SocketConnection.concurrentRead) { _ = try refused.get() }
            peer.send(Data("late\n".utf8))
            try #expect(await finished(first, "the first read").get() == Data("late\n".utf8))
            await connection.close()
        }

        try await step("a daemon outrunning the reader is held back at the queue limit, bytes in order, none lost") {
            async let accepted = daemon.accept()
            let queueLimit = 16 * 1024
            let chunk = 16 * 1024
            let connection = try await SocketConnection.connect(
                path: daemon.path, lineLimit: 64 << 20, queueLimit: queueLimit)
            let peer = await accepted
            // The client never reads. The daemon writes without waiting, a piece at a time, until the
            // socket stops taking bytes (it gives the client's read loop many chances to take more).
            let total = 2 << 20
            let piece = 8 * 1024
            var written = 0
            var stalls = 0
            var pending = Data()
            while written < total && stalls < 100_000 {
                if pending.isEmpty {
                    let start = written
                    pending = Data((0..<piece).map { UInt8(truncatingIfNeeded: (start + $0) % 251) })
                }
                let took = peer.sendWithoutWaiting(pending)
                written += took
                pending = Data(pending.dropFirst(took))
                if took == 0 {
                    stalls += 1
                    sched_yield()
                } else {
                    stalls = 0
                }
            }
            #expect(written < total, "the daemon wrote all \(total) bytes to a client that read none")
            #expect(connection.queuedBytes <= queueLimit + chunk, "queued \(connection.queuedBytes)")
            // Reading frees the loop to take more; everything the daemon wrote comes in order, none lost.
            var got = Data()
            while got.count < written { got.append(try await connection.read()) }
            #expect(got.count == written)
            #expect(got.enumerated().allSatisfy { index, byte in byte == UInt8(truncatingIfNeeded: index % 251) })
            await connection.close()
        }

        try await step("a daemon that stops reading ends the write as closed on its timeout, then the connection") {
            async let accepted = daemon.accept()
            // The product clamps a timeout to 1 ms: the 2 MiB the daemon never reads stall at once.
            let connection = try await SocketConnection.connect(path: daemon.path, writeTimeout: .milliseconds(1))
            let peer = await accepted
            defer { peer.close() }
            let write = Task { try await connection.write(Data(count: 2 << 20)) }
            let written = try await finished(write, "the stalled write")
            #expect(throws: ClientError.closed) { try written.get() }
            let ending = Task { await endOf(connection) }
            try #expect(await finished(ending, "the connection's end").get() == .closed)
        }

        try await step("more stalled writes than the pool has threads: other work still runs, the daemons going ends them") {
            let count = ProcessInfo.processInfo.activeProcessorCount + 4
            var daemons: [FakeDaemon] = []
            var peers: [FakeDaemonPeer] = []
            var connections: [SocketConnection] = []
            defer { daemons.forEach { $0.stop() } }
            for _ in 0..<count {
                let each = try FakeDaemon()
                daemons.append(each)
                async let accepted = each.accept()
                // A write stalls until the connection closes, never for a time of its own.
                connections.append(try await SocketConnection.connect(path: each.path, writeTimeout: waitLimit * 2))
                peers.append(await accepted)
            }
            defer { peers.forEach { $0.close() } }
            let ended = Count()
            let writes = connections.map { connection in
                Task.detached {
                    try? await connection.write(Data(count: 2 << 20))
                    ended.add()
                }
            }
            try await waitUntilAsync("every write begun") { peers.allSatisfy(\.hasBytesWaiting) }
            let other = Task.detached { await Task.yield() }
            _ = try await finished(other, "other work while the writes stall")
            #expect(ended.value == 0, "a write ended before the other work ran")
            peers.forEach { $0.close() }
            for connection in connections { await connection.close() }
            for write in writes { _ = try await finished(write, "a stalled write") }
        }

        try await step("a stale socket file is refused, and a dropped connection is seen by the daemon") {
            async let accepted = daemon.accept()
            weak var dropped: SocketConnection?
            do {
                let connection = try await SocketConnection.connect(path: daemon.path)
                dropped = connection
            }
            let peer = await accepted
            #expect(dropped == nil)
            #expect(peer.clientHasClosed(), "the daemon's end never saw the client leave")

            daemon.leaveStale()
            await #expect(throws: ClientError.closed) { _ = try await SocketConnection.connect(path: daemon.path) }
        }
    }
}
