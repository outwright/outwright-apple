// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient

/// An engine in memory that answers each command as its script says, over the same JSON-RPC and
/// ACP the real engine speaks: test support for the client and the screens, never a product
/// dependency.
public actor ScriptedEngine: EngineConnection {
    /// What the engine answers a command with: its events, the last of them terminal.
    public typealias Script = @Sendable (CommandRequest, _ chosen: Bool) async -> [JSONValue]
    /// A script that also knows the command's session, to put questions or send events on it
    /// while the command runs (`ask(_:session:)`, `emit(_:session:)`).
    public typealias SessionScript = @Sendable (CommandRequest, _ chosen: Bool, _ session: String) async -> [JSONValue]

    private var script: SessionScript
    private var inbox: [Data] = []
    private var waiting: CheckedContinuation<Data, any Error>?
    private var closed = false
    private var buffer = Data()
    private var sessionCount = 0
    private var permissionCount = 0
    private var answers: [Int: CheckedContinuation<JSONValue, Never>] = [:]
    /// Every command the client ran, in order.
    public private(set) var commands: [CommandRequest] = []
    /// The name each client that opened the protocol on it gave (its `clientInfo`).
    public private(set) var clientNames: [String] = []
    /// The `_meta` each client that opened the protocol on it sent with its handshake.
    public private(set) var handshakeMeta: [JSONValue] = []
    /// Every answer the client sent to a request of the engine's (a question's reply), in order.
    public private(set) var responses: [JSONValue] = []
    /// The sessions the client cancelled (ACP `session/cancel`), in order.
    public private(set) var cancelledSessions: [String] = []
    /// The command each session ran, by its session.
    public private(set) var sessionCommands: [String: CommandRequest] = [:]
    /// What sees each cancel of a session as it comes, as the engine's command would.
    private var cancelHandler: (@Sendable (String) async -> Void)?
    /// Every settings request the client sent.
    public private(set) var settingsRequests: [JSONValue] = []
    /// What a settings request answers under `_meta.ow_settings`.
    public var settingsAnswer: JSONValue = .null
    /// Answers each settings request (its `settings` object) in place of `settingsAnswer`, when set.
    public private(set) var settingsScript: (@Sendable (JSONValue) async -> JSONValue)?
    public var plan = "open"
    /// What the handshake says of the connection being the owner's (`ow_owner`).
    public var owner = true
    /// Suspended as the Go engine is (`suspend()`): every command written meanwhile waits for
    /// `resume()`, while broadcasts still go out.
    public internal(set) var suspended = false
    var held: [Data] = []
    var suspensionGuard: Task<Void, Never>?
    /// How many commands wait for `resume()`.
    public var heldCommands: Int { held.count }
    /// The contract the fake is held to (`EngineContract.current`): a command or param the engine
    /// has not is answered as the engine answers it, and an answer carrying a field the engine
    /// never sends is answered `contract_broken` instead. Nil holds it to nothing (a test of the
    /// client's own handling of what no engine sends).
    public private(set) var contract: EngineContract? = EngineContract.current
    /// The commands a test holds before they answer (`hold`, `whenHeld`, `release`).
    let holds = Holds()

    public init(_ script: @escaping Script = { _, _ in [ScriptedEngine.result()] }) {
        self.script = { request, chosen, _ in await script(request, chosen) }
    }

    public func setScript(_ script: @escaping Script) {
        self.script = { request, chosen, _ in await script(request, chosen) }
    }

    public func setSessionScript(_ script: @escaping SessionScript) {
        self.script = script
    }

    // MARK: - Events to answer with

    public static func result(_ payload: JSONValue? = nil, answer: String = "", next: String? = nil) -> JSONValue {
        var event: [String: JSONValue] = ["protocol": .number(1), "type": .string("result"), "job_id": .string("j")]
        if let payload { event["payload"] = payload }
        if !answer.isEmpty { event["answer"] = .string(answer) }
        if let next { event["next"] = .string(next) }
        return .object(event)
    }

    /// The engine's answer to a `transfer.upload` piece: the upload's token, `token`, on the first
    /// piece alone (the client names it from then on), and how much of the file it holds.
    public static func uploaded(_ request: CommandRequest, token: String) -> JSONValue {
        let received = (Int(request.params["offset"] ?? "0") ?? 0)
            + (Data(base64Encoded: request.params["data"] ?? "")?.count ?? 0)
        var payload: [String: JSONValue] = ["received": .number(Double(received))]
        if request.params["upload"] == nil { payload["upload"] = .string(token) }
        return result(.object(payload))
    }

    /// What a settings script answers for a change the daemon refuses with `code`.
    public static func settingsRefusal(_ code: String) -> JSONValue {
        .object(["refused": .string(code)])
    }

    /// What a settings script answers for a key or value the daemon does not take (an ACP
    /// invalid-params error, the reason in `data.error`).
    public static func settingsInvalid(_ reason: String) -> JSONValue {
        .object(["invalid": .string(reason)])
    }

    public static func error(_ code: String, _ message: String = "", payload: JSONValue? = nil) -> JSONValue {
        var event: [String: JSONValue] = [
            "protocol": .number(1), "type": .string("error"), "job_id": .string("j"), "code": .string(code),
            "msg": .string(message)
        ]
        if let payload { event["payload"] = payload }
        return .object(event)
    }

    /// How often a running command's session hears `alive`, as the engine says it (protocol's
    /// `AliveEvery`); nil says nothing, as an engine that stopped (`saysNoAlive()`).
    var aliveEvery: Duration? = .seconds(10)

    /// Leaves every `session/new` unanswered from now on, as an engine that stopped.
    public func answerNoSessions() { unanswered.insert("session/new") }
    /// Answers no handshake from now on, as an engine that stopped.
    public func answerNoHandshake() { unanswered.insert("initialize") }
    private var unanswered: Set<String> = []

    // MARK: - What the engine does unasked

    /// Sends a broadcast (an event of no command).
    /// A broadcast carrying a field the engine never sends is not sent (the contract): the test
    /// waiting for it fails.
    public func broadcast(_ type: String, _ payload: JSONValue) {
        if let contract, !contract.strayFields(in: payload).isEmpty { return }
        let event = JSONValue.object(["protocol": .number(1), "type": .string(type), "payload": payload])
        notify(session: "broadcasts", event: event)
    }

    /// Sends raw bytes, as a hostile or broken engine would.
    public func sendRaw(_ data: Data) {
        deliver(data)
    }

    /// Sends an event of a command while it runs, on its session.
    public func emit(_ event: JSONValue, session: String) {
        notify(session: session, event: event)
    }

    /// Puts a question to the client on a session (a command's, or one of none) and answers its
    /// `_meta.ow_answer`, `.null` when it refused.
    public func ask(_ ask: JSONValue, session: String = "s") async -> JSONValue {
        permissionCount += 1
        let id = 10_000 + permissionCount
        return await withCheckedContinuation { continuation in
            answers[id] = continuation
            send(
                .object([
                    "jsonrpc": .string("2.0"), "id": .number(Double(id)),
                    "method": .string("session/request_permission"),
                    "params": .object(["sessionId": .string(session), "_meta": .object(["ow_ask": ask])])
                ]))
        }
    }

    // MARK: - EngineConnection

    /// One connection, read by one reader, as the engine's pipe is: a read while another waits is a
    /// client (or a test sharing one fake between two clients) reading one connection twice, and is
    /// refused as a closed connection; the read already waiting keeps waiting for what comes.
    public func read() async throws(ClientError) -> Data {
        if !inbox.isEmpty {
            return inbox.removeFirst()
        }
        if closed || waiting != nil { throw .closed }
        do {
            return try await withCheckedThrowingContinuation { continuation in
                waiting = continuation
            }
        } catch {
            throw .closed
        }
    }

    public func write(_ data: Data) async throws(ClientError) {
        if closed { throw .closed }
        buffer.append(data)
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            if suspended, Self.isCommand(line) {
                held.append(line)
                continue
            }
            await handle(line)
        }
    }

    public func close() async {
        closed = true
        waiting?.resume(throwing: ClientError.closed)
        waiting = nil
    }

    // MARK: - Inside

    private func deliver(_ data: Data) {
        if let waiting {
            self.waiting = nil
            waiting.resume(returning: data)
        } else {
            inbox.append(data)
        }
    }

    private func send(_ message: JSONValue) {
        guard var line = message.data() else { return }
        line.append(0x0A)
        deliver(line)
    }

    func reply(_ id: JSONValue, _ result: JSONValue) {
        send(.object(["jsonrpc": .string("2.0"), "id": id, "result": result]))
    }

    func notify(session: String, event: JSONValue) {
        guard let text = event.data().flatMap({ String(data: $0, encoding: .utf8) }) else { return }
        send(
            .object([
                "jsonrpc": .string("2.0"), "method": .string("session/update"),
                "params": .object([
                    "sessionId": .string(session),
                    "update": .object([
                        "sessionUpdate": .string("agent_message_chunk"),
                        "content": .object(["type": .string("text"), "text": .string(text)])
                    ])
                ])
            ]))
    }

    /// The client's answer to a question asked of it.
    private func answered(_ message: JSONValue) {
        responses.append(message)
        guard case let .number(number)? = message["id"], let id = Int(exactly: number),
            let answer = answers.removeValue(forKey: id)
        else { return }
        answer.resume(returning: message["result"]?["_meta"]?["ow_answer"] ?? .null)
    }

    /// The client cancelled a session's command.
    private func cancelled(_ message: JSONValue) async {
        guard let session = message["params"]?["sessionId"]?.string else { return }
        cancelledSessions.append(session)
        await cancelHandler?(session)
    }

    func handle(_ line: Data) async {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else { return }
        guard let method = message["method"]?.string else {
            answered(message)
            return
        }
        if method == "session/cancel" {
            // A notification: no answer.
            await cancelled(message)
            return
        }
        guard let id = message["id"], !unanswered.contains(method) else { return }
        switch method {
        case "initialize":
            clientNames.append(message["params"]?["clientInfo"]?["name"]?.string ?? "")
            handshakeMeta.append(message["params"]?["_meta"] ?? .null)
            let agent = JSONValue.object(["name": .string("outwrightd"), "version": .string("0.0.0")])
            reply(id, .object(["protocolVersion": .number(1), "agentInfo": agent,
                "_meta": .object(["ow_plan": .string(plan), "ow_owner": .bool(owner)])]))
        case "session/new":
            sessionCount += 1
            reply(id, .object(["sessionId": .string("s\(sessionCount)")]))
        case "session/prompt":
            await prompt(id, message["params"])
        default:
            let error = JSONValue.object(["code": .number(-32601), "message": .string("no")])
            send(.object(["jsonrpc": .string("2.0"), "id": id, "error": error]))
        }
    }

    private func prompt(_ id: JSONValue, _ params: JSONValue?) async {
        let session = params?["sessionId"]?.string ?? ""
        let chosen = params?["_meta"]?["ow_chosen"]?.bool ?? false
        guard case let .array(blocks)? = params?["prompt"], let text = blocks.first?["text"]?.string,
            let data = text.data(using: .utf8), let request = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return }
        // At work on it until it ends, as the engine is: a script holding its answer is an engine
        // at work, however long a busy Mac keeps the test from letting it go.
        let alive = keepAlive(session)
        defer { alive?.cancel() }
        if request["control"]?.string == "settings" {
            let asked = request["settings"] ?? .null
            settingsRequests.append(asked)
            let answer = await settingsScript?(asked) ?? settingsAnswer
            // A refusal the script answers with (`settingsRefusal`) is the daemon's JSON-RPC error.
            if let code = answer["refused"]?.string {
                let error = JSONValue.object([
                    "code": .number(-32000), "message": .string(code), "data": .object(["code": .string(code)])
                ])
                send(.object(["jsonrpc": .string("2.0"), "id": id, "error": error]))
                return
            }
            if let reason = answer["invalid"]?.string {
                let error = JSONValue.object([
                    "code": .number(-32602), "message": .string("Invalid params"),
                    "data": .object(["error": .string(reason)])
                ])
                send(.object(["jsonrpc": .string("2.0"), "id": id, "error": error]))
                return
            }
            reply(id, .object(["stopReason": .string("end_turn"), "_meta": .object(["ow_settings": answer])]))
            return
        }
        var params: [String: String] = [:]
        if case let .object(given)? = request["params"] {
            for (key, value) in given { if let text = value.string { params[key] = text } }
        }
        let command = CommandRequest(
            command: request["command"]?.string ?? "", params: params, cursor: request["cursor"]?.string)
        commands.append(command)
        sessionCommands[session] = command
        guard await holds.holdIfAsked(command) else { return abandonHeld(command, id: id, session: session) }
        let (events, isCatalog) = await events(of: command, chosen: chosen, session: session)
        for event in events {
            notify(session: session, event: isCatalog ? event : held(to: contract, event, of: command.command))
        }
        reply(id, .object(["stopReason": .string("end_turn")]))
    }

    /// The event, or `contract_broken` naming the fields of its payload the engine never sends.
    private func held(to contract: EngineContract?, _ event: JSONValue, of command: String) -> JSONValue {
        guard let contract, let payload = event["payload"] else { return event }
        let stray = contract.strayFields(in: payload)
        guard !stray.isEmpty else { return event }
        return Self.error("contract_broken", "\(command)'s answer carries fields the engine has not: \(stray)")
    }
}

extension ScriptedEngine {
    public static func progress(_ note: String, payload: JSONValue? = nil) -> JSONValue {
        var event: [String: JSONValue] = [
            "protocol": .number(1), "type": .string("progress"), "job_id": .string("j"), "note": .string(note)
        ]
        if let payload { event["payload"] = payload }
        return .object(event)
    }

    /// Whether the client cancelled the session (ACP `session/cancel`): a script waiting on
    /// something ends the command as the engine does once it sees this.
    public func wasCancelled(_ session: String) -> Bool { cancelledSessions.contains(session) }
    /// Runs `handler` with the session of each cancel the client sends.
    public func setCancelHandler(_ handler: @escaping @Sendable (String) async -> Void) { cancelHandler = handler }
    /// The commands whose sessions the client cancelled, in order.
    public var cancelledCommands: [CommandRequest] { cancelledSessions.compactMap { sessionCommands[$0] } }
    /// Holds the fake to no contract: for a test of what no engine sends.
    public func holdToNoContract() { contract = nil }
    public func setPlan(_ plan: String) { self.plan = plan }
    public func setOwner(_ owner: Bool) { self.owner = owner }
    public func setSettingsAnswer(_ answer: JSONValue) { settingsAnswer = answer }
    public func setSettingsScript(_ script: @escaping @Sendable (JSONValue) async -> JSONValue) {
        settingsScript = script
    }
}

extension ScriptedEngine {
    /// What the command answers: the contract's refusal of what the engine refuses, the contract's
    /// catalog for `commands` (as the engine builds it from its registry; `isCatalog`), else the
    /// script's; a command cancelled before it answered ends as the engine ends it, `<command>_failed`.
    fileprivate func events(of command: CommandRequest, chosen: Bool, session: String) async
        -> (events: [JSONValue], isCatalog: Bool) {
        if let contract, !command.command.hasPrefix("daemon."), command.command != "commands",
            let refusal = contract.refusal(of: command) {
            return ([refusal], false)
        }
        if command.command == "commands", let contract { return ([Self.result(contract.catalog)], true) }
        let events = await script(command, chosen, session)
        if cancelledSessions.contains(session), events.last?["type"]?.string != "error" {
            return ([Self.error("\(command.command)_failed", "cancelled")], false)
        }
        return (events, false)
    }
}
