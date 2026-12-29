// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The engine's protocol (protocol.md) over a byte stream: JSON-RPC 2.0 with ACP as its
/// message layer, as every client speaks it. One ACP session per command; events of no command are
/// broadcasts. The Swift twin of the engine's Go client (engine/client).
public actor EngineClient {
    /// Answers a question the engine puts to the owner; nil refuses it.
    public typealias AskHandler = @Sendable (EngineAsk) async -> EngineAnswer?

    /// The longest line read: a setup file's piece is the largest thing that comes in one.
    static let lineLimit = 32 << 20

    let connection: any EngineConnection
    /// Who this client says it is when it opens the protocol (`outwright-ios`, `outwright-mac`).
    public nonisolated let name: String
    private let version: String
    let askHandler: AskHandler?
    private var framer = LineFramer(limit: lineLimit)
    var nextID = 0
    var replies: [Int: CheckedContinuation<JSONValue, any Error>] = [:]
    var sessions: [String: [EngineEvent]] = [:]
    /// What reads a typed call's result, by its session: the event's head and its payload as the
    /// call's type, in one read; nil for anything else, which is read whole.
    var typedReaders: [String: TypedReader] = [:]
    /// Each typed call's result payload as its type, by its session.
    var typedEnds: [String: any Sendable] = [:]
    /// What sees each running command's other events as they come, by its session.
    var progressHandlers: [String: @Sendable (EngineEvent) -> Void] = [:]
    /// What answers the questions put on each running command's session, by its session.
    var askHandlers: [String: AskHandler] = [:]
    var sessionFailures: [String: ClientError] = [:]
    var listeners: [UUID: BroadcastListener] = [:]
    /// The params each command takes, as the engine's catalog lists them: read once a connection,
    /// when first asked.
    private var catalog: [String: Set<String>]?
    private var reader: Task<Void, Never>?
    var ended: ClientError?
    /// What reads the engine's JSON: one, so a test can count what it reads.
    let decoder: JSONDecoder
    /// How long a command's session may go without a word from the engine before its call ends as
    /// not answered (`ClientError.notAnswered`); a question to the owner stops the clock.
    let answerLimit: Duration
    /// The time `answerLimit` is counted in.
    let clock: AnswerClock
    /// When the engine last said something on each running command's session.
    var lastHeard: [String: ContinuousClock.Instant] = [:]
    /// Whether the engine is suspended and parks every call until its return: no call is given up.
    var answersPaused = false
    /// The questions to the owner open on each session.
    var asking: [String: Int] = [:]
    /// What ends each running command's call when the engine falls silent (`watch`), by its session.
    var watchdogs: [String: Task<Void, Never>] = [:]
    /// What ends each request with a limit unanswered (`limitReply`), by its id.
    var limitTimers: [Int: Task<Void, Never>] = [:]
    /// What answers each question the engine put to the client, by its request's id as JSON text:
    /// cancelled when the engine withdraws the question (`$/cancel_request`) or the connection ends.
    var answering: [String: Answering] = [:]
    /// How many answers are under way, counted down once an answer has cleaned up after itself: a
    /// settle point for what comes after an answer.
    var answersUnderWay = 0

    /// One question being answered: its task, and a token of its own, so an answer that ends takes
    /// out its own entry and never that of a later question under the same id.
    struct Answering {
        let token: UUID
        let task: Task<Void, Never>
    }

    public init(connection: any EngineConnection, name: String, version: String, ask: AskHandler? = nil) {
        self.init(connection: connection, name: name, version: version, ask: ask, decoder: JSONDecoder())
    }

    init(
        connection: any EngineConnection, name: String, version: String, ask: AskHandler?, decoder: JSONDecoder,
        answerLimit: Duration = EngineClient.defaultAnswerLimit, clock: AnswerClock = AnswerClock()
    ) {
        self.connection = connection
        self.name = name
        self.version = version
        askHandler = ask
        self.decoder = decoder
        self.answerLimit = answerLimit
        self.clock = clock
    }

    /// The broadcasts an app has no use for, which it asks the engine to leave out.
    static let broadcastsWithout = ["job", "logs"]

    /// Opens the protocol: reads from the engine from now on, says who this client is and opts in
    /// to broadcasts, without those of jobs and the log. Answers the engine's plan and build version.
    public func start() async throws(ClientError) -> Handshake {
        if reader == nil {
            reader = Task { await self.readLoop() }
        }
        // An engine that stopped answers no handshake either: the same limit as a command's.
        let result = try await request(
            "initialize",
            .object([
                "protocolVersion": .number(1),
                "_meta": .object([
                    "ow_broadcasts": .bool(true),
                    "ow_broadcasts_without": .array(Self.broadcastsWithout.map(JSONValue.string))
                ]),
                "clientInfo": .object(["name": .string(name), "version": .string(version)]),
                "clientCapabilities": .object(["fs": .object([:]), "auth": .object([:])])
            ]), limit: answerLimit)
        var hello = Handshake(
            plan: result["_meta"]?["ow_plan"]?.string ?? "", version: result["agentInfo"]?["version"]?.string ?? "")
        if case let .bool(owner) = result["_meta"]?["ow_owner"] { hello.owner = owner }
        return hello
    }

    /// How many broadcasts a listener may fall behind before it loses the oldest.
    static let broadcastBuffer = 1024

    /// Every broadcast from now on, until the connection ends. A listener that falls more than its
    /// buffer behind loses the oldest, and is told with `EngineEvent.overflowed`: once while that
    /// marker waits to be taken, however many more it loses meanwhile.
    public func broadcasts() -> AsyncStream<EngineEvent> {
        let (stream, continuation) = AsyncStream<EngineEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(Self.broadcastBuffer))
        if ended != nil {
            continuation.finish()
            return stream
        }
        let key = UUID()
        listeners[key] = BroadcastListener(continuation: continuation)
        continuation.onTermination = { _ in Task { await self.dropListener(key) } }
        return stream
    }

    private func dropListener(_ key: UUID) {
        listeners[key] = nil
    }

    /// Whether the engine's `command` takes `param`, as its catalog (`commands`) says: what a client
    /// newer than its daemon asks before it sends a param the daemon may not know. A catalog that
    /// can't be read is an error for the call that asked (read again next time), never a daemon
    /// without the param.
    public func takes(_ param: String, in command: String) async throws(ClientError) -> Bool {
        if catalog == nil {
            let read = try await call("commands", as: Catalog.self).value
            let listed = read.commands.map { ($0.name, Set(($0.params ?? []).map(\.name))) }
            catalog = Dictionary(listed, uniquingKeysWith: { first, _ in first })
        }
        return catalog?[command]?.contains(param) ?? false
    }

    /// Runs a command and answers its terminal event's page; an error event throws `.engine`.
    /// `chosen` carries the owner's answer to an `owner_choice` (`_meta.ow_chosen`). `progress` sees
    /// the command's other events live, in order, as they come (a pairing code while the command
    /// waits for its scan). `ask` answers the questions put on this command's session (a setup's);
    /// without it they go to the client's own handler. Cancelling the calling task cancels the
    /// command on its session (`session/cancel`), a read or a job; the call still answers how it ended.
    public func run(
        _ request: CommandRequest, chosen: Bool = false, progress: (@Sendable (EngineEvent) -> Void)? = nil,
        ask: AskHandler? = nil
    ) async throws(ClientError) -> EngineEvent {
        try await runToEnd(request, chosen: chosen, progress: progress, ask: ask).0
    }

    /// Reads an event's head and its payload as a call's type, once; nil when it is not a result of
    /// that shape.
    typealias TypedReader = @Sendable (JSONDecoder, Data) -> (EngineEvent, any Sendable)?

    /// What a call cancelled before its command was asked for ends with, as the engine's own cancel.
    static let cancelledBeforePrompt = ClientError.engine(code: "cancelled", message: "", payload: nil)

    /// Runs a command to its terminal event: the event (only its head when `typed` read it) and
    /// what `typed` read of it. A call cancelled before the command is asked for never asks for it.
    private func runToEnd(
        _ request: CommandRequest, chosen: Bool, typed: TypedReader? = nil,
        progress: (@Sendable (EngineEvent) -> Void)?, ask: AskHandler?
    ) async throws(ClientError) -> (EngineEvent, (any Sendable)?) {
        if Task.isCancelled { throw Self.cancelledBeforePrompt }
        let limit = answerLimit
        let session = try await self.request(
            "session/new", .object(["cwd": .string("/"), "mcpServers": .array([])]), limit: limit)
        guard let id = session["sessionId"]?.string else { throw .malformed }
        if Task.isCancelled { throw Self.cancelledBeforePrompt }
        open(session: id, typed: typed, progress: progress, ask: ask)
        defer { close(session: id) }
        let written = Self.promptWritten
        let params = try Self.prompt(request, session: id, chosen: chosen)
        let prompted: Result<JSONValue, ClientError> = await withTaskCancellationHandler {
            do throws(ClientError) {
                return .success(
                    try await self.request(
                        "session/prompt", .object(params),
                        sent: { promptID in
                            self.watchdogs[id] = Task { await self.watch(session: id, prompt: promptID, limit: limit) }
                        }, written: { written?.set($0) }))
            } catch {
                return .failure(error)
            }
        } onCancel: {
            Task { await self.cancel(session: id) }
        }
        if case .failure(let error) = prompted { throw error }
        return try ending(session: id)
    }

    /// Opens a running command's session: what sees, answers and reads its events.
    func open(
        session id: String, typed: TypedReader?, progress: (@Sendable (EngineEvent) -> Void)?, ask: AskHandler?
    ) {
        sessions[id] = []
        progressHandlers[id] = progress
        askHandlers[id] = ask
        typedReaders[id] = typed
        lastHeard[id] = clock.now()
    }

    /// Forgets everything of a session whose command has ended.
    func close(session id: String) {
        watchdogs.removeValue(forKey: id)?.cancel()
        lastHeard[id] = nil
        asking[id] = nil
        sessions[id] = nil
        typedReaders[id] = nil
        typedEnds[id] = nil
        sessionFailures[id] = nil
        progressHandlers[id] = nil
        askHandlers[id] = nil
    }

    /// The `session/prompt` params that run the command on the session.
    private static func prompt(
        _ request: CommandRequest, session id: String, chosen: Bool
    ) throws(ClientError) -> [String: JSONValue] {
        guard let text = try? JSONEncoder().encode(request), let prompt = String(data: text, encoding: .utf8) else {
            throw .malformed
        }
        var params: [String: JSONValue] = [
            "sessionId": .string(id), "prompt": .array([.object(["type": .string("text"), "text": .string(prompt)])])
        ]
        if chosen {
            params["_meta"] = .object(["ow_chosen": .bool(true)])
        }
        return params
    }

    /// How the session's command ended: its terminal event and what the typed reader read of it.
    private func ending(session id: String) throws(ClientError) -> (EngineEvent, (any Sendable)?) {
        if let failure = sessionFailures[id] {
            throw failure
        }
        guard let end = (sessions[id] ?? []).last(where: \.isTerminal) else {
            throw .malformed
        }
        if end.type == "error" {
            throw .engine(code: end.code ?? "", message: end.message ?? "", payload: end.payload)
        }
        return (end, typedEnds[id])
    }

    /// Runs a command and reads its payload as `R`, with the cursor of the next page; `progress` and
    /// `ask` as `run` has them.
    public func call<R: Decodable & Sendable>(
        _ command: String, _ params: [String: String] = [:], cursor: String? = nil, chosen: Bool = false,
        as type: R.Type, progress: (@Sendable (EngineEvent) -> Void)? = nil, ask: AskHandler? = nil
    ) async throws(ClientError) -> Page<R> {
        // The result is read once, off the main actor, straight into what it is.
        let (end, typed) = try await runToEnd(
            CommandRequest(command: command, params: params, cursor: cursor), chosen: chosen,
            typed: { decoder, data in
                guard let read = try? decoder.decode(TypedEnd<R>.self, from: data), read.head.type == "result" else {
                    return nil
                }
                return (read.head, TypedPayload(payload: read.payload))
            }, progress: progress, ask: ask)
        guard let read = typed as? TypedPayload<R> else { throw .malformed }
        let value: R
        if let payload = read.payload {
            value = payload
        } else if let empty = try? decoder.decode(R.self, from: Data("{}".utf8)) {
            value = empty
        } else {
            throw .malformed
        }
        return Page(value: value, next: end.next, answer: end.answer)
    }

    /// Cancels the command running on the session (ACP's `session/cancel`, a notification): the
    /// engine ends it, a read or a job, and it answers how it ended.
    func cancel(session: String) async {
        guard sessions[session] != nil else { return }
        await send(
            .object([
                "jsonrpc": .string("2.0"), "method": .string("session/cancel"),
                "params": .object(["sessionId": .string(session)])
            ]))
    }

    /// Ends the connection; every call waiting ends with `.closed`.
    public func close() async {
        await connection.close()
        finish(.closed)
    }

    private func readLoop() async {
        while ended == nil {
            let data: Data
            do {
                data = try await connection.read()
            } catch {
                finish(error)
                return
            }
            let lines: [Data]
            do {
                lines = try framer.push(data)
            } catch {
                finish(error)
                return
            }
            for line in lines {
                handle(line)
            }
        }
    }

    private func finish(_ error: ClientError) {
        guard ended == nil else { return }
        ended = error
        for continuation in replies.values {
            continuation.resume(throwing: error)
        }
        replies = [:]
        // Nobody is left to take an answer: every question open is taken down.
        for entry in answering.values { entry.task.cancel() }
        answering = [:]
        for listener in listeners.values {
            listener.continuation.finish()
        }
        listeners = [:]
    }
}
