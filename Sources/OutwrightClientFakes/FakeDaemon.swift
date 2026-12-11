// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Darwin
public import Foundation
import OutwrightClient

/// The daemon's end of an accepted connection.
public final class FakeDaemonPeer: @unchecked Sendable {
    private let descriptor: Int32
    private let lock = NSLock()
    private var open = true

    init(_ descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        close()
    }

    /// Writes all of `data` to the client; stops when the client has gone.
    public func send(_ data: Data) {
        var sent = 0
        data.withUnsafeBytes { buffer in
            while sent < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress.map { $0 + sent }, buffer.count - sent)
                if count <= 0 { return }
                sent += count
            }
        }
    }

    /// Writes as much of `data` as the socket takes without waiting; how many bytes that was.
    public func sendWithoutWaiting(_ data: Data) -> Int {
        let flags = fcntl(descriptor, F_GETFL)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        defer { _ = fcntl(descriptor, F_SETFL, flags) }
        return data.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress.map { $0 + sent }, buffer.count - sent)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { break }
                sent += count
            }
            return sent
        }
    }

    /// Up to `count` bytes from the client; empty once it has closed or `timeout` (the tests' hang
    /// guard) has passed.
    public func receive(_ count: Int, timeout: Duration = waitLimit) -> Data {
        var limit = socketTimeout(timeout)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: count)
        let got = Darwin.read(descriptor, &buffer, count)
        return got > 0 ? Data(buffer[0..<got]) : Data()
    }

    /// Whether the client has closed its end (a read answers end of file within `timeout`, the
    /// tests' hang guard).
    public func clientHasClosed(within timeout: Duration = waitLimit) -> Bool {
        var limit = socketTimeout(timeout)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var byte: UInt8 = 0
        return Darwin.read(descriptor, &byte, 1) == 0
    }

    /// Whether bytes from the client wait unread: a write of the client's has begun.
    public var hasBytesWaiting: Bool {
        var byte: UInt8 = 0
        return recv(descriptor, &byte, 1, MSG_PEEK | MSG_DONTWAIT) > 0
    }

    public func close() {
        let wasOpen = lock.withLock {
            defer { open = false }
            return open
        }
        if wasOpen { Darwin.close(descriptor) }
    }
}

/// A daemon's socket in a home of its own (a short path under /tmp, as a socket path is
/// short): it accepts one connection at a time and hands the accepted end to the test.
public final class FakeDaemon: @unchecked Sendable {
    public let home: URL
    public let path: String
    private let listener: Int32
    private let lock = NSLock()
    private var listening = true

    public init(home: URL? = nil) throws {
        let base = home ?? URL(fileURLWithPath: "/tmp/ow-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let socketPath = try DaemonSocket.path(home: base)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw ClientError.closed }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in socketPath.utf8.enumerated() { buffer[index] = byte }
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(descriptor, 4) == 0 else {
            Darwin.close(descriptor)
            throw ClientError.closed
        }
        self.home = base
        self.path = socketPath
        listener = descriptor
    }

    /// Waits for a client; its connection, from the daemon's side.
    public func accept() async -> FakeDaemonPeer {
        let listener = listener
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: FakeDaemonPeer(Darwin.accept(listener, nil, nil)))
            }
        }
    }

    public func stop() {
        leaveStale()
        try? FileManager.default.removeItem(at: home)
    }

    /// The socket file left behind with no one listening, as after a crash.
    public func leaveStale() {
        let wasListening = lock.withLock {
            defer { listening = false }
            return listening
        }
        if wasListening { Darwin.close(listener) }
    }
}

/// `timeout` as a socket's receive timeout. The fraction of a second is kept, and the result is
/// never zero, which SO_RCVTIMEO reads as no timeout at all: a sub-second limit stays a limit.
func socketTimeout(_ timeout: Duration) -> timeval {
    let (seconds, attoseconds) = timeout.components
    guard seconds >= 0, attoseconds >= 0 else { return timeval(tv_sec: 0, tv_usec: 1) }
    let micros = Int32(clamping: attoseconds / 1_000_000_000_000)
    if seconds == 0 && micros == 0 { return timeval(tv_sec: 0, tv_usec: 1) }
    return timeval(tv_sec: Int(clamping: seconds), tv_usec: micros)
}
