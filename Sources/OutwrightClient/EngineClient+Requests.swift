// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The client's JSON-RPC requests to the engine, each answered by its reply.
extension EngineClient {
    /// Sends a request and answers its reply. `limit` ends it as not answered when no reply came
    /// within it; `sent` is told the request's id, and `written` true as it goes to the engine,
    /// false when it could not be written.
    func request(
        _ method: String, _ params: JSONValue, limit: Duration? = nil, sent: ((Int) -> Void)? = nil,
        written: (@Sendable (Bool) -> Void)? = nil
    ) async throws(ClientError) -> JSONValue {
        if let ended { throw ended }
        nextID += 1
        let id = nextID
        sent?(id)
        if let limit { limitReply(id, within: limit) }
        let message = JSONValue.object([
            "jsonrpc": .string("2.0"), "id": .number(Double(id)), "method": .string(method), "params": params
        ])
        guard var line = message.data() else { throw .malformed }
        line.append(0x0A)
        do {
            return try await withCheckedThrowingContinuation { continuation in
                replies[id] = continuation
                Task {
                    do throws(ClientError) {
                        written?(true)
                        try await connection.write(line)
                    } catch {
                        written?(false)
                        self.fail(id, error)
                    }
                }
            }
        } catch let error as ClientError {
            throw error
        } catch {
            throw .malformed
        }
    }

    func fail(_ id: Int, _ error: ClientError) {
        limitTimers.removeValue(forKey: id)?.cancel()
        replies.removeValue(forKey: id)?.resume(throwing: error)
    }

    func send(_ message: JSONValue) async {
        guard var line = message.data() else { return }
        line.append(0x0A)
        try? await connection.write(line)
    }
}
