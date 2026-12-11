// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient
public import Synchronization

/// The bound engine's pipe in memory: what is written is kept, reads answer `reads` in turn.
public final class FakePipe: BoundPipe {
    public init() {}

    public let written = Mutex<[Data]>([])
    public let reads = Mutex<[Data]>([])
    public let fails = Mutex(false)
    public let closed = Mutex(false)

    public func read(_ limit: Int) throws(BindingError) -> Data {
        if fails.withLock({ $0 }) { throw BindingError(words: "closed pipe") }
        return reads.withLock { $0.isEmpty ? Data() : $0.removeFirst() }
    }

    public func write(_ data: Data) throws(BindingError) {
        if fails.withLock({ $0 }) { throw BindingError(words: "closed pipe") }
        written.withLock { $0.append(data) }
    }

    public func close() { closed.withLock { $0 = true } }
}

/// The bound engine in memory, recording its lifecycle calls.
public final class FakeBoundEngine: BoundEngine {
    public init() {}

    public let pipeGiven = FakePipe()
    public let calls = Mutex<[String]>([])
    public let suspensions = Mutex<[Int64]>([])
    public let refreshes = Mutex<[(account: String, deadline: Int64)]>([])
    /// The words a lifecycle call fails with; none when nil.
    public let failure = Mutex<String?>(nil)

    private func check() throws(BindingError) {
        if let words = failure.withLock({ $0 }) { throw BindingError(words: words) }
    }

    public func pipe() throws(BindingError) -> any BoundPipe {
        try check()
        return pipeGiven
    }

    public func suspend(millis: Int64) throws(BindingError) {
        try check()
        suspensions.withLock { $0.append(millis) }
        calls.withLock { $0.append("suspend") }
    }

    public func resume() throws(BindingError) {
        try check()
        calls.withLock { $0.append("resume") }
    }

    public func refresh(account: String, deadlineMillis: Int64) throws(BindingError) -> Data {
        try check()
        refreshes.withLock { $0.append((account, deadlineMillis)) }
        return Data("{}".utf8)
    }

    public func interrupt() { calls.withLock { $0.append("interrupt") } }

    public func close() { calls.withLock { $0.append("close") } }
}

/// The binding's two ways in, recording which was taken, on what home and with which values.
public final class FakeBinding: EngineBinding {
    public init() {}

    public let engine = FakeBoundEngine()
    /// One way in taken: which, on what home, with which values.
    public struct Opening: Sendable {
        public let mode: String
        public let home: String
        public let build: Data
    }

    public let opened = Mutex<[Opening]>([])
    /// The words the start fails with; none when nil.
    public let refusal = Mutex<String?>(nil)

    public func start(home: String, build: Data) throws(BindingError) -> any BoundEngine {
        try open("start", home, build)
    }

    public func open(home: String, build: Data) throws(BindingError) -> any BoundEngine {
        try open("once", home, build)
    }

    private func open(_ mode: String, _ home: String, _ build: Data) throws(BindingError) -> any BoundEngine {
        opened.withLock { $0.append(Opening(mode: mode, home: home, build: build)) }
        if let words = refusal.withLock({ $0 }) { throw BindingError(words: words) }
        return engine
    }
}
