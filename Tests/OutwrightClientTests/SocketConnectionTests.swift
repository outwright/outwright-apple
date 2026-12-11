// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Darwin
import Foundation
@testable import OutwrightClient
import OutwrightClientFakes
import Testing

/// Reads until `count` bytes have come.
private func readBytes(_ connection: SocketConnection, _ count: Int) async throws -> Data {
    var got = Data()
    while got.count < count { got.append(try await connection.read()) }
    return got
}

@Suite struct SocketConnectionTests {
    @Test func readsWhatTheDaemonWrites() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        async let accepted = daemon.accept()
        let connection = try await SocketConnection.connect(path: daemon.path)
        let peer = await accepted
        peer.send(Data("hello\n".utf8))
        #expect(try await readBytes(connection, 6) == Data("hello\n".utf8))
        try await connection.write(Data("back\n".utf8))
        #expect(peer.receive(5) == Data("back\n".utf8))
        await connection.close()
    }

    @Test func closeEndsAPendingRead() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        async let accepted = daemon.accept()
        let connection = try await SocketConnection.connect(path: daemon.path)
        _ = await accepted
        let pending = Task { () -> ClientError? in
            do { _ = try await connection.read(); return nil } catch { return error as? ClientError }
        }
        try await waitUntilAsync("the read waiting") { connection.hasWaitingRead }
        await connection.close()
        #expect(try await finished(pending).get() == .closed)
    }

    @Test func theDaemonEndingEndsTheRead() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        async let accepted = daemon.accept()
        let connection = try await SocketConnection.connect(path: daemon.path)
        await accepted.close()
        await #expect(throws: ClientError.closed) { _ = try await connection.read() }
    }

    @Test func aStaleSocketFileIsRefused() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        daemon.leaveStale()
        await #expect(throws: ClientError.closed) { _ = try await SocketConnection.connect(path: daemon.path) }
    }

    @Test func noSocketIsRefused() async throws {
        let home = URL(fileURLWithPath: "/tmp/ow-none-\(UUID().uuidString.prefix(8))")
        let path = try DaemonSocket.path(home: home)
        await #expect(throws: ClientError.closed) { _ = try await SocketConnection.connect(path: path) }
    }

    @Test func anOverlongHomeIsATypedError() {
        let home = URL(fileURLWithPath: "/tmp/" + String(repeating: "h", count: 120))
        #expect(throws: ClientError.malformed) { _ = try DaemonSocket.path(home: home) }
        let wide = URL(fileURLWithPath: "/" + String(repeating: "ö", count: 60))
        #expect(throws: ClientError.malformed) { _ = try DaemonSocket.path(home: wide) }
    }

    @Test func aHomeJustWithinTheLimitIsAccepted() throws {
        let tail = "/daemon.sock"
        let home = "/" + String(repeating: "h", count: 103 - tail.utf8.count - 1)
        #expect(try DaemonSocket.path(home: URL(fileURLWithPath: home)) == home + tail)
    }

    /// Reads until the connection ends; the error it ends with.
    private func endOf(_ connection: SocketConnection) async -> ClientError? {
        do {
            while true { _ = try await connection.read() }
        } catch {
            return error
        }
    }

    @Test func anOversizeLineEndsMalformed() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        async let accepted = daemon.accept()
        let connection = try await SocketConnection.connect(path: daemon.path, lineLimit: 1024)
        let peer = await accepted
        DispatchQueue.global().async { peer.send(Data(repeating: 0x61, count: 8192)) }
        #expect(await endOf(connection) == .malformed)
    }

    @Test func anOversizeLineInsideOneChunkEndsMalformed() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        async let accepted = daemon.accept()
        let connection = try await SocketConnection.connect(path: daemon.path, lineLimit: 1024)
        let peer = await accepted
        peer.send(Data((String(repeating: "a", count: 2000) + "\n").utf8))
        #expect(await endOf(connection) == .malformed)
    }

    @Test func anOversizeLineAcrossChunksEndsMalformed() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        async let accepted = daemon.accept()
        let connection = try await SocketConnection.connect(path: daemon.path, lineLimit: 1024)
        let peer = await accepted
        peer.send(Data(repeating: 0x61, count: 600))
        #expect(try await readBytes(connection, 600).count == 600)
        peer.send(Data((String(repeating: "a", count: 600) + "\n").utf8))
        #expect(await endOf(connection) == .malformed)
    }

    @Test func linesWithinTheLimitPass() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        async let accepted = daemon.accept()
        let connection = try await SocketConnection.connect(path: daemon.path, lineLimit: 1024)
        let peer = await accepted
        peer.send(Data((String(repeating: "a", count: 1000) + "\n").utf8))
        peer.send(Data((String(repeating: "b", count: 1000) + "\n").utf8))
        peer.send(Data((String(repeating: "c", count: 600)).utf8))
        peer.send(Data((String(repeating: "c", count: 400) + "\n").utf8))
        #expect(try await readBytes(connection, 3003).count == 3003)
        await connection.close()
    }

    @Test func aSecondReadAtOnceFailsAndTheFirstStillAnswers() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        async let accepted = daemon.accept()
        let connection = try await SocketConnection.connect(path: daemon.path)
        let peer = await accepted
        let first = Task { try await connection.read() }
        try await waitUntilAsync("the first read waiting") { connection.hasWaitingRead }
        let second = Task { try await connection.read() }
        let refused = try await finished(second, "the second read")
        #expect(throws: SocketConnection.concurrentRead) { _ = try refused.get() }
        peer.send(Data("late\n".utf8))
        #expect(try await finished(first).get() == Data("late\n".utf8))
        await connection.close()
    }

    @Test func aDaemonOutrunningTheReaderIsHeldBack() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        async let accepted = daemon.accept()
        let queueLimit = 64 * 1024
        let chunk = 64 * 1024
        let connection = try await SocketConnection.connect(
            path: daemon.path, lineLimit: 64 << 20, queueLimit: queueLimit)
        let peer = await accepted
        // The client never reads. The daemon writes without waiting, a piece at a time, until the
        // socket stops taking bytes (it gives the client's read loop many chances to take more).
        let total = 8 << 20
        let piece = 16 * 1024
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
        let inOrder = got.enumerated().allSatisfy { index, byte in byte == UInt8(truncatingIfNeeded: index % 251) }
        #expect(inOrder)
        await connection.close()
    }

    /// A daemon that stops reading while the app writes: the write fails on its timeout while the
    /// daemon still reads nothing, and the connection ends, which is what has the app reach the
    /// daemon again.
    @Test func testStalledDaemonTimesOutAndReconnects() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        async let accepted = daemon.accept()
        let connection = try await SocketConnection.connect(path: daemon.path, writeTimeout: .milliseconds(300))
        let peer = await accepted
        defer { peer.close() }
        let write = Task { try await connection.write(Data(count: 16 << 20)) }
        let written = try await finished(write, "the stalled write")
        #expect(throws: ClientError.closed) { try written.get() }
        let ending = Task { await endOf(connection) }
        #expect(try await finished(ending).get() == .closed)
    }

    /// Writes stalled on daemons that stopped reading hold no thread of the concurrency pool: more of
    /// them than the pool has threads, and other work still runs while every one of them is stalled.
    @Test func aStalledWriteHoldsNoPoolThread() async throws {
        let count = ProcessInfo.processInfo.activeProcessorCount + 4
        var daemons: [FakeDaemon] = []
        var peers: [FakeDaemonPeer] = []
        var connections: [SocketConnection] = []
        defer { daemons.forEach { $0.stop() } }
        for _ in 0..<count {
            let daemon = try FakeDaemon()
            daemons.append(daemon)
            async let accepted = daemon.accept()
            // A write stalls until the connection closes, never for a time of its own.
            connections.append(try await SocketConnection.connect(path: daemon.path, writeTimeout: waitLimit * 2))
            peers.append(await accepted)
        }
        defer { peers.forEach { $0.close() } }
        let ended = Count()
        let writes = connections.map { connection in
            Task.detached {
                try? await connection.write(Data(count: 16 << 20))
                ended.add()
            }
        }
        // Every write under way: its daemon has bytes of it waiting, and the rest stall.
        try await waitUntilAsync("every write begun") { peers.allSatisfy(\.hasBytesWaiting) }
        let other = Task.detached { await Task.yield() }
        _ = try await finished(other, "other work while the writes stall")
        #expect(ended.value == 0, "a write ended before the other work ran")
        // The daemons going ends the writes.
        peers.forEach { $0.close() }
        for connection in connections { await connection.close() }
        for write in writes { _ = try await finished(write) }
    }

    @Test func droppingTheConnectionEndsIt() async throws {
        let daemon = try FakeDaemon()
        defer { daemon.stop() }
        async let accepted = daemon.accept()
        weak var dropped: SocketConnection?
        do {
            let connection = try await SocketConnection.connect(path: daemon.path)
            dropped = connection
        }
        let peer = await accepted
        #expect(dropped == nil)
        #expect(peer.clientHasClosed(), "the daemon's end never saw the client leave")
    }
}

/// A flag one thread sets and another reads.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set() {
        lock.withLock { value = true }
    }
}

/// A count several threads add to.
private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func add() {
        lock.withLock { count += 1 }
    }
}
