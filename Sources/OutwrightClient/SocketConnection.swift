// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Darwin
public import Foundation

/// Where a daemon listens for its clients: `daemon.sock` in its home (the engine's
/// `protocol.SocketPath`).
public enum DaemonSocket {
    /// The longest socket path a `sockaddr_un` holds on Darwin (`sun_path` is 104 bytes with its NUL).
    static let pathLimit = 103

    /// The socket in `home`; `.malformed` when its path does not fit a `sockaddr_un`.
    public static func path(home: URL) throws(ClientError) -> String {
        let path = home.appendingPathComponent("daemon.sock").path
        guard path.utf8.count <= pathLimit else { throw .malformed }
        return path
    }
}

/// Measures lines across chunks: the length of the line being read, so a line over the limit is
/// found wherever it falls, inside one chunk or across several.
struct LineLengthGuard {
    let limit: Int
    private var run = 0

    init(limit: Int) {
        self.limit = limit
    }

    /// Whether every line `chunk` completes or continues is within the limit.
    mutating func accepts(_ chunk: Data) -> Bool {
        var start = chunk.startIndex
        while let newline = chunk[start...].firstIndex(of: 0x0A) {
            let (length, overflow) = run.addingReportingOverflow(chunk.distance(from: start, to: newline))
            if overflow || length > limit { return false }
            run = 0
            start = chunk.index(after: newline)
        }
        let (length, overflow) = run.addingReportingOverflow(chunk.distance(from: start, to: chunk.endIndex))
        run = overflow ? Int.max : length
        return run <= limit
    }
}

/// What the read loop has received and not yet handed on, and the one read waiting for it. The
/// read loop waits while `queueLimit` bytes are queued, so a daemon that outruns the reader is
/// held back by the socket instead of growing memory.
private final class Mailbox: @unchecked Sendable {
    private let condition = NSCondition()
    private let queueLimit: Int
    private var chunks: [Data] = []
    private var queued = 0
    private var ended: ClientError?
    private var waiter: CheckedContinuation<Result<Data, ClientError>, Never>?

    init(queueLimit: Int) {
        self.queueLimit = queueLimit
    }

    /// Blocks the read loop while the queue is full; false once the stream has ended.
    func waitForRoom() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while queued >= queueLimit && ended == nil { condition.wait() }
        return ended == nil
    }

    func push(_ data: Data) {
        condition.lock()
        if ended == nil {
            if let waiter {
                self.waiter = nil
                condition.unlock()
                waiter.resume(returning: .success(data))
                return
            }
            chunks.append(data)
            queued += data.count
        }
        condition.unlock()
    }

    /// Ends the stream with `error`; the first ending stands. What is queued is still read first.
    func finish(_ error: ClientError) {
        condition.lock()
        if ended == nil { ended = error }
        let waiter = chunks.isEmpty ? self.waiter : nil
        if waiter != nil { self.waiter = nil }
        condition.broadcast()
        condition.unlock()
        waiter?.resume(returning: .failure(ended ?? error))
    }

    /// Whether a read waits for what comes.
    var hasWaiter: Bool {
        condition.lock()
        defer { condition.unlock() }
        return waiter != nil
    }

    /// The bytes received and not yet read.
    var queuedBytes: Int {
        condition.lock()
        defer { condition.unlock() }
        return queued
    }

    func next() async -> Result<Data, ClientError> {
        await withCheckedContinuation { continuation in
            condition.lock()
            if !chunks.isEmpty {
                let data = chunks.removeFirst()
                queued -= data.count
                condition.broadcast()
                condition.unlock()
                continuation.resume(returning: .success(data))
            } else if let ended {
                condition.unlock()
                continuation.resume(returning: .failure(ended))
            } else if waiter != nil {
                condition.unlock()
                continuation.resume(returning: .failure(SocketConnection.concurrentRead))
            } else {
                waiter = continuation
                condition.unlock()
            }
        }
    }
}

/// The socket's descriptor, shared by the connection and its read loop: it is closed when the last
/// of them lets go, so neither can meet a descriptor number another socket has taken.
private final class Descriptor: @unchecked Sendable {
    let number: Int32
    private let lock = NSLock()
    private var shut = false

    init(_ number: Int32) {
        self.number = number
    }

    deinit {
        Darwin.close(number)
    }

    var isShut: Bool {
        lock.withLock { shut }
    }

    /// Ends both directions, once; a read waiting on the socket ends.
    func shutDown() {
        let first = lock.withLock {
            defer { shut = true }
            return !shut
        }
        if first { _ = Darwin.shutdown(number, SHUT_RDWR) }
    }
}

/// A byte stream to a daemon over its Unix socket (the Mac app's, and any Swift client's on a Mac).
/// A detached thread reads; `read()` hands on what it received. A line longer than `lineLimit`
/// ends the connection `.malformed`, as the protocol client's own limit does.
///
/// One reader at a time: a `read()` while another waits fails with `concurrentRead`. Dropping the
/// connection without `close()` ends it as `close()` does. Writes run one at a time on a queue of
/// their own, never on the caller's thread; a daemon that takes nothing for `writeTimeout` ends
/// the connection, so its client reaches the daemon again.
public final class SocketConnection: EngineConnection, @unchecked Sendable {
    /// What a second `read()` waiting beside another fails with.
    public static let concurrentRead = ClientError.engine(
        code: "concurrent_read", message: "another read is already waiting", payload: nil)

    private let descriptor: Descriptor
    private let mailbox: Mailbox
    private let writes = DispatchQueue(label: "outwright.socket.write")

    private init(descriptor: Descriptor, mailbox: Mailbox) {
        self.descriptor = descriptor
        self.mailbox = mailbox
    }

    deinit {
        descriptor.shutDown()
        mailbox.finish(.closed)
    }

    /// Connects to the daemon at `path`; a refused or absent socket (none listening, a file left by
    /// a crash) throws `.closed`. At most `queueLimit` bytes wait unread before the socket is left
    /// unread (default 4 MiB). A write the daemon takes nothing of for `writeTimeout` ends it.
    public static func connect(
        path: String, lineLimit: Int? = nil, queueLimit: Int = 4 << 20, writeTimeout: Duration = .seconds(10)
    ) async throws(ClientError) -> SocketConnection {
        let bytes = Array(path.utf8)
        guard bytes.count <= DaemonSocket.pathLimit else { throw .malformed }
        let limit = lineLimit ?? EngineClient.lineLimit
        // The blocking connect runs off the caller's executor.
        typealias Opened = Result<SocketConnection, ClientError>
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Opened, Never>) in
            DispatchQueue.global().async {
                continuation.resume(
                    returning: open(bytes, lineLimit: limit, queueLimit: queueLimit, writeTimeout: writeTimeout))
            }
        }
        return try result.get()
    }

    private static func open(
        _ path: [UInt8], lineLimit: Int, queueLimit: Int, writeTimeout: Duration
    ) -> Result<SocketConnection, ClientError> {
        let number = socket(AF_UNIX, SOCK_STREAM, 0)
        guard number >= 0 else { return .failure(.closed) }
        let descriptor = Descriptor(number)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in path.enumerated() { buffer[index] = byte }
        }
        var one: Int32 = 1
        _ = setsockopt(number, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        // A write blocked this long fails (EAGAIN) instead of waiting for a daemon that stopped reading.
        let (seconds, attoseconds) = max(writeTimeout, .milliseconds(1)).components
        var timeout = timeval(
            tv_sec: Int(clamping: seconds), tv_usec: Int32(clamping: attoseconds / 1_000_000_000_000))
        _ = setsockopt(number, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(number, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard status == 0 else { return .failure(.closed) }
        let mailbox = Mailbox(queueLimit: max(queueLimit, 1))
        startReading(descriptor, mailbox, lineLimit: lineLimit)
        return .success(SocketConnection(descriptor: descriptor, mailbox: mailbox))
    }

    /// The read loop holds the descriptor and the mailbox, never the connection, so a dropped
    /// connection ends it.
    private static func startReading(_ descriptor: Descriptor, _ mailbox: Mailbox, lineLimit: Int) {
        let thread = Thread {
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            var lines = LineLengthGuard(limit: lineLimit)
            while mailbox.waitForRoom() {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor.number, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else {
                    mailbox.finish(.closed)
                    return
                }
                let chunk = Data(buffer[0..<count])
                guard lines.accepts(chunk) else {
                    mailbox.finish(.malformed)
                    descriptor.shutDown()
                    return
                }
                mailbox.push(chunk)
            }
        }
        thread.name = "outwright.socket.read"
        thread.start()
    }

    /// The bytes received and not yet read, for tests of the bound.
    var queuedBytes: Int { mailbox.queuedBytes }

    /// Whether a `read()` waits for what comes: a settle point for tests.
    var hasWaitingRead: Bool { mailbox.hasWaiter }

    public func read() async throws(ClientError) -> Data {
        try await mailbox.next().get()
    }

    public func write(_ data: Data) async throws(ClientError) {
        guard !descriptor.isShut else { throw .closed }
        let descriptor = descriptor
        let mailbox = mailbox
        let sent = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            writes.async {
                let sent = !descriptor.isShut && Self.sendAll(data, to: descriptor.number)
                if !sent {
                    // A daemon that stopped reading, or went: the connection ends, and its client
                    // reaches the daemon again.
                    descriptor.shutDown()
                    mailbox.finish(.closed)
                }
                continuation.resume(returning: sent)
            }
        }
        guard sent else { throw .closed }
    }

    /// Writes all of `data`; false when the socket does not take it, or took nothing within its
    /// timeout.
    private static func sendAll(_ data: Data, to number: Int32) -> Bool {
        var sent = 0
        return data.withUnsafeBytes { buffer -> Bool in
            while sent < buffer.count {
                let count = Darwin.write(number, buffer.baseAddress.map { $0 + sent }, buffer.count - sent)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }

    public func close() async {
        descriptor.shutDown()
        mailbox.finish(.closed)
    }
}
