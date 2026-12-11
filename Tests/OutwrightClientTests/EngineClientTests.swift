// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
@testable import OutwrightClient
import OutwrightClientFakes
import Testing

private struct Folders: Decodable, Sendable, Equatable {
    struct Folder: Decodable, Sendable, Equatable { let id: String }
    let folders: [Folder]
}

/// The client over a fake held to no engine's contract: these tests are of the client's own
/// framing, with commands no engine has.
private func started(_ engine: ScriptedEngine, ask: EngineClient.AskHandler? = nil) async throws -> EngineClient {
    await engine.holdToNoContract()
    let client = EngineClient(connection: engine, name: "test", version: "1", ask: ask)
    _ = try await client.start()
    return client
}

@Suite struct EngineClientTests {
    @Test func handshakeAnswersThePlan() async throws {
        let engine = ScriptedEngine()
        await engine.setPlan("full")
        let client = EngineClient(connection: engine, name: "test", version: "1")
        let hello = try await client.start()
        #expect(hello.plan == "full")
        #expect(hello.version == "0.0.0")
    }

    @Test func handshakeSaysWhetherTheConnectionIsTheOwners() async throws {
        let engine = ScriptedEngine()
        await engine.setOwner(false)
        #expect(try await EngineClient(connection: engine, name: "test", version: "1").start().owner == false)
        let verified = ScriptedEngine()
        await verified.setOwner(true)
        #expect(try await EngineClient(connection: verified, name: "test", version: "1").start().owner == true)
    }

    @Test func callAnswersTheResultsPayload() async throws {
        let engine = ScriptedEngine { request, _ in
            [ScriptedEngine.result(.object(["folders": .array([.object(["id": .string("f\(request.params["n"] ?? "")")])])]), next: "c2")]
        }
        let client = try await started(engine)
        let page = try await client.call("mail.folders", ["n": "7"], as: Folders.self)
        #expect(page.value == Folders(folders: [.init(id: "f7")]))
        #expect(page.next == "c2")
        #expect(await engine.commands.map(\.command) == ["mail.folders"])
    }

    @Test func callMapsAnErrorEventAndAnOwnerChoice() async throws {
        let engine = ScriptedEngine { request, chosen in
            if request.command == "mail.missing" { return [ScriptedEngine.error("not_found", "gone")] }
            if chosen { return [ScriptedEngine.result()] }
            return [ScriptedEngine.error("owner_choice", "Send it unencrypted?", payload: .object(["unencrypted": .bool(true)]))]
        }
        let client = try await started(engine)
        await #expect(throws: ClientError.engine(code: "not_found", message: "gone", payload: nil)) {
            _ = try await client.run(CommandRequest(command: "mail.missing"))
        }
        do {
            _ = try await client.run(CommandRequest(command: "mail.write"))
            Issue.record("no owner_choice")
        } catch {
            #expect(error.ownerChoice == OwnerChoice(text: "Send it unencrypted?", report: .object(["unencrypted": .bool(true)])))
        }
        let end = try await client.run(CommandRequest(command: "mail.write"), chosen: true)
        #expect(end.type == "result")
    }

    @Test func progressIsSeenBeforeTheEnd() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.progress("one"), ScriptedEngine.progress("two"), ScriptedEngine.result()] }
        let client = try await started(engine)
        let notes = Notes()
        _ = try await client.run(CommandRequest(command: "x"), progress: { notes.add($0.note ?? "") })
        #expect(notes.all == ["one", "two"])
    }

    @Test func progressArrivesLiveWhileTheCommandRuns() async throws {
        let engine = ScriptedEngine()
        let notes = Notes()
        await engine.setSessionScript { _, _, session in
            await engine.emit(ScriptedEngine.progress("one"), session: session)
            await engine.emit(ScriptedEngine.progress("two"), session: session)
            // The command waits until its client has seen the notes, as a pairing code waits for
            // its scan: notes held back to the end would never be seen.
            try? await waitUntilAsync("the client seeing the notes") { notes.all.count >= 2 }
            return [ScriptedEngine.result(.object(["seen": .number(Double(notes.all.count))]))]
        }
        let client = try await started(engine)
        let end = try await client.run(CommandRequest(command: "x"), progress: { notes.add($0.note ?? "") })
        #expect(end.payload?["seen"] == .number(2))
        #expect(notes.all == ["one", "two"])
    }

    @Test func asksOnACommandsSessionGoToItsOwnHandler() async throws {
        let engine = ScriptedEngine()
        await engine.setSessionScript { _, _, session in
            let answer = await engine.ask(.object(["id": .string("q1"), "text": .string("Which?")]), session: session)
            return [ScriptedEngine.result(.object(["answered": answer["text"] ?? .null]))]
        }
        let client = try await started(engine) { _ in EngineAnswer(text: "the client's") }
        let end = try await client.run(CommandRequest(command: "setup.import"), ask: { _ in EngineAnswer(text: "the command's") })
        #expect(end.payload?["answered"]?.string == "the command's")
        // A question on no command's session still goes to the client's own handler.
        let other = await engine.ask(.object(["id": .string("q2"), "text": .string("Which?")]), session: "elsewhere")
        #expect(other["text"]?.string == "the client's")
        // Once the command ended its handler is gone: a late question on its session is the client's.
        let late = await engine.ask(.object(["id": .string("q3"), "text": .string("Which?")]), session: "s1")
        #expect(late["text"]?.string == "the client's")
    }

    /// Cancelling the calling task sends ACP's `session/cancel` for the command's session, whether
    /// or not an event has named its job yet; the engine ends the command, and the call answers how.
    @Test(arguments: [false, true])
    func testCancelSendsSessionCancel(beforeAnyEvent: Bool) async throws {
        let engine = ScriptedEngine()
        let running = Notes()
        await engine.setSessionScript { _, _, session in
            running.add("running")
            // Before any event the command waits for the cancel; after one, it says where it is first.
            if beforeAnyEvent { try? await waitUntilAsync("the cancel") { await engine.wasCancelled(session) } }
            await engine.emit(ScriptedEngine.progress("waiting"), session: session)
            try? await waitUntilAsync("the cancel") { await engine.wasCancelled(session) }
            guard await engine.wasCancelled(session) else { return [ScriptedEngine.result()] }
            return [ScriptedEngine.error("setup.pair_failed", "cancelled")]
        }
        let client = try await started(engine)
        let seen = Notes()
        let pairing = Task { try await client.run(CommandRequest(command: "setup.pair"), progress: { seen.add($0.note ?? "") }) }
        try await waitUntilAsync(beforeAnyEvent ? "the command running" : "its first event") {
            !(beforeAnyEvent ? running.all : seen.all).isEmpty
        }
        pairing.cancel()
        let ended = try await finished(pairing)
        #expect(throws: ClientError.engine(code: "setup.pair_failed", message: "cancelled", payload: nil)) {
            _ = try ended.get()
        }
        #expect(await engine.cancelledCommands.map(\.command) == ["setup.pair"])
        #expect(await engine.commands.allSatisfy { $0.command != "daemon.cancel" }, "the session's cancel ends it")
    }

    /// A call cancelled by the time its session is open never asks the engine to run the command:
    /// it ends as cancelled, and the engine saw no prompt.
    @Test func testCancelBeforePromptSendsNoPrompt() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result()] }
        let client = try await started(engine)
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.run(CommandRequest(command: "mail.send"))
        }
        await #expect(throws: ClientError.engine(code: "cancelled", message: "", payload: nil)) {
            _ = try await call.value
        }
        #expect(await engine.commands.isEmpty)
    }

    /// Each event the engine sends is read once: a broadcast, a run's end and a call's end.
    @Test func testEngineLineParsedOnce() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["folders": .array([])]))] }
        let decoder = CountingDecoder()
        await engine.holdToNoContract()
        let client = EngineClient(connection: engine, name: "test", version: "1", ask: nil, decoder: decoder)
        _ = try await client.start()
        let stream = await client.broadcasts()
        decoder.reset()
        await engine.broadcast("mail", .object(["folder": .string("f7")]))
        var events = stream.makeAsyncIterator()
        #expect(await events.next()?.type == "mail")
        #expect(decoder.events == 1, "a broadcast")
        decoder.reset()
        _ = try await client.run(CommandRequest(command: "x"))
        #expect(decoder.events == 1, "a run's end")
        decoder.reset()
        _ = try await client.call("mail.folders", as: Folders.self)
        #expect(decoder.events == 1, "a call's end")
    }

    /// The apps show neither jobs nor the log: they say so when they open the protocol.
    @Test func testAppsSayWithoutJobAndLogs() async throws {
        let engine = ScriptedEngine()
        _ = try await EngineClient(connection: engine, name: "test", version: "1").start()
        let meta = try #require(await engine.handshakeMeta.first)
        #expect(meta["ow_broadcasts"]?.bool == true)
        #expect(meta["ow_broadcasts_without"] == .array([.string("job"), .string("logs")]))
    }

    /// A listener too slow for the broadcasts loses the oldest; it is told, so what it shows is
    /// read again rather than left behind.
    @Test func testOverflowIsTold() async throws {
        let engine = ScriptedEngine()
        let client = try await started(engine)
        let stream = await client.broadcasts()
        for index in 0..<1_100 {
            await engine.broadcast("mail", .object(["folder": .string("f\(index)")]))
        }
        await engine.broadcast("mail", .object(["folder": .string("last")]))
        // A command's answer comes after the broadcasts on the pipe: once it is in, all of them are.
        _ = try await client.run(CommandRequest(command: "x"))
        var types: [String] = []
        for await event in stream {
            types.append(event.type)
            if event.payload?["folder"]?.string == "last" { break }
        }
        #expect(types.contains(EngineEvent.overflowed.type))
    }

    /// However far behind a listener falls, it holds one overflow marker at a time, not one per
    /// broadcast lost: a storm of broadcasts is one look again, and the markers take no room from
    /// the broadcasts.
    @Test func anOverflowIsToldOnceWhileItsMarkerWaits() async throws {
        let engine = ScriptedEngine()
        let client = try await started(engine)
        let stream = await client.broadcasts()
        for index in 0..<1_300 {
            await engine.broadcast("mail", .object(["folder": .string("f\(index)")]))
        }
        await engine.broadcast("mail", .object(["folder": .string("last")]))
        _ = try await client.run(CommandRequest(command: "x"))
        var types: [String] = []
        for await event in stream {
            types.append(event.type)
            if event.payload?["folder"]?.string == "last" { break }
        }
        #expect(types.filter { $0 == EngineEvent.overflowed.type }.count == 1)
    }

    /// Once the listener has taken the marker, a later overflow is told again.
    @Test func anOverflowAfterTheMarkerWasTakenIsToldAgain() async throws {
        let engine = ScriptedEngine()
        let client = try await started(engine)
        let stream = await client.broadcasts()
        var events = stream.makeAsyncIterator()
        for round in 0..<2 {
            for index in 0..<1_100 {
                await engine.broadcast("mail", .object(["folder": .string("\(round)-\(index)")]))
            }
            await engine.broadcast("mail", .object(["folder": .string("last \(round)")]))
            _ = try await client.run(CommandRequest(command: "x"))
            var markers = 0
            while let event = await events.next() {
                if event.type == EngineEvent.overflowed.type { markers += 1 }
                if event.payload?["folder"]?.string == "last \(round)" { break }
            }
            #expect(markers == 1, "round \(round)")
        }
    }

    @Test func attentionArrivesOnTheBroadcasts() async throws {
        let engine = ScriptedEngine()
        let client = try await started(engine)
        let stream = await client.broadcasts()
        await engine.broadcast("attention", .object(["account": .string("a1")]))
        var it = stream.makeAsyncIterator()
        let event = await it.next()
        #expect(event?.type == "attention")
        #expect(event?.payload?["account"]?.string == "a1")
    }

    /// A call's answer is read once into what it is: the same answer as before, its cursor beside it.
    @Test func testCallDecodesItsPage() async throws {
        let rows = (0..<300).map { JSONValue.object(["id": .string("f\($0)")]) }
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["folders": .array(rows)]), next: "n")] }
        let client = try await started(engine)
        let page = try await client.call("mail.folders", as: Folders.self)
        #expect(page.value.folders.count == 300)
        #expect(page.value.folders.last?.id == "f299")
        #expect(page.next == "n")
    }

    @Test func broadcastsArriveOnTheirStream() async throws {
        let engine = ScriptedEngine()
        let client = try await started(engine)
        let stream = await client.broadcasts()
        await engine.broadcast("mail", .object(["folder": .string("f7")]))
        var it = stream.makeAsyncIterator()
        let event = await it.next()
        #expect(event?.type == "mail")
        #expect(event?.payload?["folder"]?.string == "f7")
    }

    @Test func framesAcrossReadBoundaries() async throws {
        let engine = ScriptedEngine()
        let client = try await started(engine)
        let stream = await client.broadcasts()
        let event = #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"b","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"{\"protocol\":1,\"type\":\"sync\"}"}}}}"#
        let both = Data((event + "\n" + event + "\n").utf8)
        await engine.sendRaw(both.prefix(17))
        await engine.sendRaw(both.dropFirst(17).prefix(both.count - 40))
        await engine.sendRaw(both.suffix(23))
        var it = stream.makeAsyncIterator()
        #expect(await it.next()?.type == "sync")
        #expect(await it.next()?.type == "sync")
    }

    @Test func callEndsWhenThePipeCloses() async throws {
        let engine = ScriptedEngine()
        engine.hold("slow")
        defer { engine.release("slow") }
        let client = try await started(engine)
        let call = Task { try await client.run(CommandRequest(command: "slow")) }
        try await engine.whenHeld("slow")
        await engine.close()
        let ended = try await finished(call)
        #expect(throws: ClientError.closed) { _ = try ended.get() }
    }

    @Test func unknownEventsAreIgnoredAndNewerProtocolRefused() async throws {
        let engine = ScriptedEngine { request, _ in
            if request.command == "newer" {
                return [.object(["protocol": .number(2), "type": .string("result"), "job_id": .string("j")])]
            }
            return [.object(["protocol": .number(1), "type": .string("sparkle")]), ScriptedEngine.result()]
        }
        let client = try await started(engine)
        #expect(try await client.run(CommandRequest(command: "x")).type == "result")
        await #expect(throws: ClientError.protocolTooNew) { _ = try await client.run(CommandRequest(command: "newer")) }
    }

    @Test func askIsAnsweredThroughTheHandler() async throws {
        let engine = ScriptedEngine()
        _ = try await started(engine) { ask in EngineAnswer(text: ask.text == "Which?" ? "that" : "no") }
        let answer = await engine.ask(.object(["id": .string("q1"), "text": .string("Which?")]))
        #expect(answer["text"]?.string == "that")
    }

    /// The engine withdraws a question it no longer waits on (ACP `$/cancel_request` on the
    /// `session/request_permission` request): the handler answering it is cancelled, and the reply
    /// is the `cancelled` outcome.
    @Test func testCancelRequestCancelsTheAskHandler() async throws {
        let engine = ScriptedEngine()
        let seen = Notes()
        let held = TestGate()
        defer { held.open() }
        _ = try await started(engine) { _ in
            seen.add("asked")
            await withTaskCancellationHandler { await held.wait() } onCancel: { held.open() }
            seen.add(Task.isCancelled ? "cancelled" : "never cancelled")
            return EngineAnswer(text: "ok")
        }
        await engine.sendRaw(Data((Self.permissionRequest(id: 7) + "\n").utf8))
        try await waitUntilAsync("the handler asked") { !seen.all.isEmpty }
        await engine.sendRaw(Data(#"{"jsonrpc":"2.0","method":"$/cancel_request","params":{"requestId":7}}"#.utf8 + [0x0A]))
        try await waitUntilAsync("the reply") { await !engine.responses.isEmpty }
        #expect(seen.all == ["asked", "cancelled"])
        let reply = await engine.responses.first
        #expect(reply?["id"] == .number(7))
        #expect(reply?["result"]?["outcome"]?["outcome"]?.string == "cancelled")
    }

    /// A question put again under the id of one still being answered: the first one's answer
    /// finishing leaves the second's handler where `$/cancel_request` still finds it.
    @Test func testAReusedRequestIdKeepsTheLaterQuestionCancellable() async throws {
        let engine = ScriptedEngine()
        let seen = Notes()
        let first = TestGate()
        let second = TestGate()
        defer {
            first.open()
            second.open()
        }
        let client = try await started(engine) { ask in
            seen.add(ask.text)
            if ask.text == "First?" {
                await first.wait()
                return EngineAnswer(text: "ok")
            }
            // Held until cancelled, or until the test ends.
            await withTaskCancellationHandler { await second.wait() } onCancel: { second.open() }
            seen.add(Task.isCancelled ? "second cancelled" : "second never cancelled")
            return nil
        }
        await engine.sendRaw(Data((Self.permissionRequest(id: 9, text: "First?") + "\n").utf8))
        try await waitUntilAsync("the first asked") { seen.all.contains("First?") }
        await engine.sendRaw(Data((Self.permissionRequest(id: 9, text: "Second?") + "\n").utf8))
        try await waitUntilAsync("the second asked") { seen.all.contains("Second?") }
        first.open()
        try await waitUntilAsync("the first answered") { await !engine.responses.isEmpty }
        // The first's answer has cleaned up after itself: only the second's is still under way.
        try await waitUntilAsync("the first's answer ended") { await client.answersUnderWay == 1 }
        await engine.sendRaw(Data(#"{"jsonrpc":"2.0","method":"$/cancel_request","params":{"requestId":9}}"#.utf8 + [0x0A]))
        try await waitUntilAsync("the second ended") { seen.all.contains(where: { $0.hasPrefix("second ") }) }
        #expect(seen.all.contains("second cancelled"))
    }

    /// The connection to the engine lost while a question is open: its handler is cancelled, so
    /// whatever shows the question takes it down.
    @Test func testEngineLostTakesConfirmsDown() async throws {
        let engine = ScriptedEngine()
        let seen = Notes()
        let held = TestGate()
        defer { held.open() }
        _ = try await started(engine) { _ in
            seen.add("asked")
            await withTaskCancellationHandler { await held.wait() } onCancel: { held.open() }
            seen.add(Task.isCancelled ? "cancelled" : "never cancelled")
            return nil
        }
        await engine.sendRaw(Data((Self.permissionRequest(id: 8) + "\n").utf8))
        try await waitUntilAsync("the handler asked") { !seen.all.isEmpty }
        await engine.close()
        try await waitUntilAsync("the handler ended") { seen.all.count >= 2 }
        #expect(seen.all == ["asked", "cancelled"])
    }

    /// A confirm put on no command's session, as the daemon sends one with the JSON-RPC `id`.
    private static func permissionRequest(id: Int, text: String = "Send?") -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"session/request_permission","params":{"sessionId":"b","_meta":{"ow_ask":{"id":"q1","kind":"confirm","text":"\#(text)"}}}}"#
    }

    @Test func settingsTravelAsTheControl() async throws {
        let engine = ScriptedEngine()
        await engine.setSettingsAnswer(.object(["value": .bool(false)]))
        let client = try await started(engine)
        let value = try await client.settings("set", key: "focused", value: .bool(false))
        #expect(value["value"]?.bool == false)
        #expect(await engine.settingsRequests.first?["key"]?.string == "focused")
    }
}

/// Counts what it decodes that is an engine event (the text inside the protocol's line), whatever
/// shape it is read as.
private final class CountingDecoder: JSONDecoder, @unchecked Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var count = 0

    var events: Int { lock.withLock { count } }
    func reset() { lock.withLock { count = 0 } }

    override func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        if type != JSONValue.self { lock.withLock { count += 1 } }
        return try super.decode(type, from: data)
    }
}

/// Notes collected from another task.
private final class Notes: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var notes: [String] = []
    func add(_ note: String) { lock.withLock { notes.append(note) } }
    var all: [String] { lock.withLock { notes } }
}
