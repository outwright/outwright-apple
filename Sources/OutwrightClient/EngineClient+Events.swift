// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The events and questions the engine sends.
extension EngineClient {
    func handle(_ line: Data) {
        guard let message = try? decoder.decode(JSONValue.self, from: line) else { return }
        if let method = message["method"]?.string {
            if method == "session/update" {
                update(message["params"])
            } else if method == "session/request_permission", let id = message["id"] {
                let params = message["params"]
                let token = UUID()
                let task = Task { await self.answer(id, params, token: token) }
                if let key = Self.requestKey(id) { answering[key] = Answering(token: token, task: task) }
            } else if method == "$/cancel_request" {
                // The engine no longer waits on the question: whatever shows it takes it down.
                if let key = message["params"]?["requestId"].flatMap(Self.requestKey) {
                    answering.removeValue(forKey: key)?.task.cancel()
                }
            } else if let id = message["id"] {
                Task {
                    await self.send(
                        .object([
                            "jsonrpc": .string("2.0"), "id": id,
                            "error": .object(["code": .number(-32601), "message": .string("method not found")])
                        ]))
                }
            }
            return
        }
        guard case let .number(number)? = message["id"], let id = Int(exactly: number) else { return }
        if let result = message["result"] {
            limitTimers.removeValue(forKey: id)?.cancel()
            replies.removeValue(forKey: id)?.resume(returning: result)
        } else {
            let error = message["error"]
            let code = error?["data"]?["code"]?.string ?? ""
            let text = error?["message"]?.string ?? ""
            let failure = ClientError.engine(code: code, message: text, payload: nil)
            limitTimers.removeValue(forKey: id)?.cancel()
            replies.removeValue(forKey: id)?.resume(throwing: failure)
        }
    }

    private func update(_ params: JSONValue?) {
        guard let session = params?["sessionId"]?.string,
            params?["update"]?["sessionUpdate"]?.string == "agent_message_chunk",
            let text = params?["update"]?["content"]?["text"]?.string, let data = text.data(using: .utf8)
        else { return }
        guard let event = read(data, on: session) else { return }
        if event.protocolVersion > engineProtocolVersion || event.protocolVersion < 1 {
            if sessions[session] != nil {
                sessionFailures[session] = .protocolTooNew
            }
            return
        }
        if sessions[session] != nil { lastHeard[session] = clock.now() }
        // The engine at work on the command: heard, and nothing more.
        if event.type == "alive" { return }
        if sessions[session] != nil, !EngineEvent.broadcastTypes.contains(event.type) {
            if event.isTerminal {
                sessions[session]?.append(event)
            } else {
                progressHandlers[session]?(event)
            }
            return
        }
        guard EngineEvent.broadcastTypes.contains(event.type) else { return }
        for key in listeners.keys {
            listeners[key]?.yield(event)
        }
    }

    /// An event read once: a typed call's result straight into the call's type, every other event
    /// whole. (A typed call's progress or error is read a second time, whole.)
    private func read(_ data: Data, on session: String) -> EngineEvent? {
        if let reader = typedReaders[session], let (head, payload) = reader(decoder, data) {
            typedEnds[session] = payload
            return head
        }
        return try? decoder.decode(EngineEvent.self, from: data)
    }

    /// A JSON-RPC request id as text, the same for the request and a `$/cancel_request` naming it.
    private static func requestKey(_ id: JSONValue) -> String? {
        switch id {
        case .number, .string: id.data().flatMap { String(data: $0, encoding: .utf8) }
        default: nil
        }
    }

    private func answer(_ id: JSONValue, _ params: JSONValue?, token: UUID) async {
        answersUnderWay &+= 1
        defer {
            if let key = Self.requestKey(id), answering[key]?.token == token { answering[key] = nil }
            answersUnderWay &-= 1
        }
        let ask = params?["_meta"]?["ow_ask"]?.decode(EngineAsk.self)
        let session = params?["sessionId"]?.string
        let handler = session.flatMap { askHandlers[$0] } ?? askHandler
        var reply: EngineAnswer?
        if let ask, let handler {
            if let session, sessions[session] != nil { asking[session, default: 0] += 1 }
            reply = await handler(ask)
            if let session, sessions[session] != nil {
                asking[session, default: 1] -= 1
                lastHeard[session] = clock.now()
            }
        }
        // A question withdrawn while it was shown is answered as refused, whatever came back.
        if Task.isCancelled { reply = nil }
        let result: JSONValue
        if let reply, let encoded = try? JSONEncoder().encode(reply),
            let value = try? decoder.decode(JSONValue.self, from: encoded) {
            result = .object([
                "outcome": .object(["outcome": .string("selected"), "optionId": .string("answered")]),
                "_meta": .object(["ow_answer": value])
            ])
        } else {
            result = .object(["outcome": .object(["outcome": .string("cancelled")])])
        }
        await send(.object(["jsonrpc": .string("2.0"), "id": id, "result": result]))
    }
}
