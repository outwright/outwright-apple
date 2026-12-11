// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// A byte stream to the engine: the in-memory pipe of an app that links it, or a daemon's socket.
public protocol EngineConnection: Sendable {
    /// The next bytes the engine sent, as many as are there; `ClientError.closed` once it has ended.
    func read() async throws(ClientError) -> Data
    /// Sends bytes to the engine.
    func write(_ data: Data) async throws(ClientError)
    /// Ends the connection; a read waiting then ends with `.closed`.
    func close() async
}

/// Splits a byte stream into lines (newline-delimited JSON-RPC, as the engine frames it), each at
/// most `limit` bytes: a longer one is `.malformed`, so a hostile stream can't grow memory. Each
/// byte is looked through once, however many pieces a line comes in.
struct LineFramer: Sendable {
    let limit: Int
    /// The unfinished line, and anything after it not yet looked through.
    private var buffer = Data()
    /// How far into `buffer` holds no newline: the next piece is looked through from there.
    private(set) var searched = 0

    init(limit: Int) {
        self.limit = limit
    }

    /// The whole lines `data` completes, oldest first.
    mutating func push(_ data: Data) throws(ClientError) -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        var start = buffer.startIndex
        var from = buffer.index(start, offsetBy: searched)
        while let end = buffer[from...].firstIndex(of: 0x0A) {
            guard buffer.distance(from: start, to: end) <= limit else { throw .malformed }
            if end > start { lines.append(Data(buffer[start..<end])) }
            start = buffer.index(after: end)
            from = start
        }
        // What is left is the start of the next line: kept alone, once per piece.
        if start > buffer.startIndex { buffer = Data(buffer[start...]) }
        searched = buffer.count
        guard buffer.count <= limit else { throw .malformed }
        return lines
    }
}
