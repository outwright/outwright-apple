// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightClient
import OutwrightClientFakes

private struct Folders: Decodable, Sendable, Equatable {
    struct Folder: Decodable, Sendable, Equatable { let id: String }
    let folders: [Folder]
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

/// A confirm put on no command's session, as the daemon sends one with the JSON-RPC `id`.
private func permissionRequest(id: Int, text: String = "Send?") -> Data {
    Data(#"{"jsonrpc":"2.0","id":\#(id),"method":"session/request_permission","params":{"sessionId":"b","_meta":{"ow_ask":{"id":"q1","kind":"confirm","text":"\#(text)"}}}}"#.utf8 + [0x0A])
}

private func cancelRequest(_ id: Int) -> Data {
    Data(#"{"jsonrpc":"2.0","method":"$/cancel_request","params":{"requestId":\#(id)}}"#.utf8 + [0x0A])
}

/// The client's side of the protocol to the engine: the handshake, calls and their ends, progress,
/// questions and cancels, the broadcasts, framing and the contract the fakes are held to.
@Suite struct EngineClientScenarioTests {
    @Test(.scenario) func theClientAndTheEngineTalk() async throws {
        let engine = ScriptedEngine()
        await engine.holdToNoContract()
        await engine.setPlan("full")
        await engine.setOwner(false)
        let asker = AskHandlerBox()
        let client = EngineClient(connection: engine, name: "test", version: "1", ask: { await asker.answer($0) })
        let stream = await client.broadcasts()
        var events = stream.makeAsyncIterator()

        try await step("start reads the plan and the owner flag, and says the apps want neither jobs nor the log") {
            let hello = try await client.start()
            #expect(hello.plan == "full")
            #expect(hello.version == "0.0.0")
            #expect(hello.owner == false)
            let meta = try #require(await engine.handshakeMeta.first)
            #expect(meta["ow_broadcasts"]?.bool == true)
            #expect(meta["ow_broadcasts_without"] == .array([.string("job"), .string("logs")]))
        }

        try await step("a call answers the result's payload and its next cursor, and a long page decodes whole") {
            await engine.setScript { request, _ in
                let count = Int(request.params["n"] ?? "") ?? 1
                let rows = (0..<count).map { JSONValue.object(["id": .string("f\($0)")]) }
                return [ScriptedEngine.result(.object(["folders": .array(rows)]), next: "c2")]
            }
            let page = try await client.call("mail.folders", ["n": "1"], as: Folders.self)
            #expect(page.value == Folders(folders: [.init(id: "f0")]))
            #expect(page.next == "c2")
            #expect(await engine.commands.map(\.command) == ["mail.folders"])
            let long = try await client.call("mail.folders", ["n": "300"], as: Folders.self)
            #expect(long.value.folders.count == 300 && long.value.folders.last?.id == "f299")
        }

        try await step("an error event is a typed error with the engine's code, an owner choice is mapped as such") {
            await engine.setScript { request, chosen in
                if request.command == "mail.missing" { return [ScriptedEngine.error("not_found", "gone")] }
                if chosen { return [ScriptedEngine.result()] }
                return [ScriptedEngine.error("owner_choice", "Send it unencrypted?", payload: .object(["unencrypted": .bool(true)]))]
            }
            await #expect(throws: ClientError.engine(code: "not_found", message: "gone", payload: nil)) {
                _ = try await client.run(CommandRequest(command: "mail.missing"))
            }
            do throws(ClientError) {
                _ = try await client.run(CommandRequest(command: "mail.write"))
                Issue.record("no owner_choice")
            } catch {
                #expect(error.ownerChoice == OwnerChoice(text: "Send it unencrypted?", report: .object(["unencrypted": .bool(true)])))
            }
            let end = try await client.run(CommandRequest(command: "mail.write"), chosen: true)
            #expect(end.type == "result")
        }

        try await step("progress is seen live, before the command's end") {
            let notes = Notes()
            await engine.setSessionScript { _, _, session in
                await engine.emit(ScriptedEngine.progress("one"), session: session)
                await engine.emit(ScriptedEngine.progress("two"), session: session)
                // The command waits until its client has seen the notes, as a pairing code waits for
                // its scan: notes held back to the end would never be seen.
                try? await waitUntilAsync("the client seeing the notes") { notes.all.count >= 2 }
                return [ScriptedEngine.result(.object(["seen": .number(Double(notes.all.count))]))]
            }
            let end = try await client.run(CommandRequest(command: "x"), progress: { notes.add($0.note ?? "") })
            #expect(end.payload?["seen"] == .number(2))
            #expect(notes.all == ["one", "two"])
        }

        try await step("an ask on a command's session goes to its own handler, any other to the client's") {
            await asker.set { _ in EngineAnswer(text: "the client's") }
            await engine.setSessionScript { _, _, session in
                let answer = await engine.ask(.object(["id": .string("q1"), "text": .string("Which?")]), session: session)
                return [ScriptedEngine.result(.object(["answered": answer["text"] ?? .null]))]
            }
            let end = try await client.run(CommandRequest(command: "setup.import"), ask: { _ in EngineAnswer(text: "the command's") })
            #expect(end.payload?["answered"]?.string == "the command's")
            let other = await engine.ask(.object(["id": .string("q2"), "text": .string("Which?")]), session: "elsewhere")
            #expect(other["text"]?.string == "the client's")
            // Once the command ended its handler is gone: a late question on its session is the client's.
            let late = await engine.ask(.object(["id": .string("q3"), "text": .string("Which?")]), session: "s1")
            #expect(late["text"]?.string == "the client's")
        }

        try await step("the engine withdrawing a question cancels its handler; a reused request id keeps the later one cancellable") {
            let seen = Notes()
            let held = TestGate()
            defer { held.open() }
            await asker.set { _ in
                seen.add("asked")
                await withTaskCancellationHandler { await held.wait() } onCancel: { held.open() }
                seen.add(Task.isCancelled ? "cancelled" : "never cancelled")
                return EngineAnswer(text: "ok")
            }
            await engine.sendRaw(permissionRequest(id: 7))
            try await waitUntilAsync("the handler asked") { !seen.all.isEmpty }
            await engine.sendRaw(cancelRequest(7))
            try await waitUntilAsync("the reply") { await engine.responses.last?["id"] == .number(7) }
            #expect(seen.all == ["asked", "cancelled"])
            #expect(await engine.responses.last?["result"]?["outcome"]?["outcome"]?.string == "cancelled")

            // A question put again under the id of one still being answered: the first's answer
            // finishing leaves the second's handler where `$/cancel_request` still finds it.
            let later = Notes()
            let first = TestGate()
            let second = TestGate()
            defer {
                first.open()
                second.open()
            }
            await asker.set { ask in
                later.add(ask.text)
                if ask.text == "First?" {
                    await first.wait()
                    return EngineAnswer(text: "ok")
                }
                await withTaskCancellationHandler { await second.wait() } onCancel: { second.open() }
                later.add(Task.isCancelled ? "second cancelled" : "second never cancelled")
                return nil
            }
            let answered = await engine.responses.count
            await engine.sendRaw(permissionRequest(id: 9, text: "First?"))
            try await waitUntilAsync("the first asked") { later.all.contains("First?") }
            await engine.sendRaw(permissionRequest(id: 9, text: "Second?"))
            try await waitUntilAsync("the second asked") { later.all.contains("Second?") }
            first.open()
            try await waitUntilAsync("the first answered") { await engine.responses.count > answered }
            try await waitUntilAsync("the first's answer ended") { await client.answersUnderWay == 1 }
            await engine.sendRaw(cancelRequest(9))
            try await waitUntilAsync("the second ended") { later.all.contains(where: { $0.hasPrefix("second ") }) }
            #expect(later.all.contains("second cancelled"))
        }

        try await step("cancelling the call before its prompt sends no prompt, after it sends session/cancel") {
            await engine.setScript { _, _ in [ScriptedEngine.result()] }
            let before = await engine.commands.count
            let call = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await client.run(CommandRequest(command: "mail.send"))
            }
            let ended = try await finished(call, "the cancelled call")
            #expect(throws: ClientError.engine(code: "cancelled", message: "", payload: nil)) { _ = try ended.get() }
            #expect(await engine.commands.count == before)

            for beforeAnyEvent in [false, true] {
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
                let seen = Notes()
                let pairing = Task { try await client.run(CommandRequest(command: "setup.pair"), progress: { seen.add($0.note ?? "") }) }
                try await waitUntilAsync(beforeAnyEvent ? "the command running" : "its first event") {
                    !(beforeAnyEvent ? running.all : seen.all).isEmpty
                }
                pairing.cancel()
                let result = try await finished(pairing, "the pairing")
                #expect(throws: ClientError.engine(code: "setup.pair_failed", message: "cancelled", payload: nil)) {
                    _ = try result.get()
                }
            }
            #expect(await engine.cancelledCommands.map(\.command) == ["setup.pair", "setup.pair"])
            #expect(await engine.commands.allSatisfy { $0.command != "daemon.cancel" }, "the session's cancel ends it")
        }

        try await step("broadcasts arrive in order on their stream, a push broadcast is kept") {
            await engine.broadcast("attention", .object(["account": .string("a1")]))
            await engine.broadcast("mail", .object(["folder": .string("f7")]))
            await engine.broadcast("push", .object(["accounts": .array([
                .object(["id": .string("a1"), "state": .string("pending"), "extra": .string("x")]),
                .object(["id": .string("a2"), "state": .string("failed"), "code": .string("push_limit")]),
                .object(["id": .string("a3"), "state": .string("failed")]),
                .object(["id": .string("a4"), "state": .string("on")]),
                .object(["id": .string("a5"), "state": .string("off")]),
                .object(["id": .string("a6"), "state": .string("later")]),
                .object(["state": .string("on")])
            ])]))
            let attention = await events.next()
            #expect(attention?.type == "attention")
            #expect(attention?.payload?["account"]?.string == "a1")
            let mail = await events.next()
            #expect(mail?.type == "mail")
            #expect(mail?.payload?["folder"]?.string == "f7")
            let push = await events.next()
            #expect(push?.type == "push")
            #expect(push?.pushChanges == [
                PushChange(account: "a1", state: .pending),
                PushChange(account: "a2", state: .failed(code: "push_limit")),
                PushChange(account: "a3", state: .failed(code: nil)),
                PushChange(account: "a4", state: .enabled),
                PushChange(account: "a5", state: .disabled)
            ])
        }

        try await step("a slow listener loses the oldest and is told once while its marker waits, and again after it was taken") {
            await engine.setScript { _, _ in [ScriptedEngine.result()] }
            for round in 0..<2 {
                for index in 0..<1_300 {
                    await engine.broadcast("mail", .object(["folder": .string("\(round)-\(index)")]))
                }
                await engine.broadcast("mail", .object(["folder": .string("last \(round)")]))
                // A command's answer comes after the broadcasts on the pipe: once it is in, all of them are.
                _ = try await client.run(CommandRequest(command: "x"))
                var markers = 0
                while let event = await events.next() {
                    if event.type == EngineEvent.overflowed.type { markers += 1 }
                    if event.payload?["folder"]?.string == "last \(round)" { break }
                }
                #expect(markers == 1, "round \(round)")
            }
        }

        try await step("lines split across reads and several in one read are each parsed once, in order") {
            let line = #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"b","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"{\"protocol\":1,\"type\":\"sync\"}"}}}}"#
            let both = Data((line + "\n" + line + "\n").utf8)
            await engine.sendRaw(both.prefix(17))
            await engine.sendRaw(both.dropFirst(17).prefix(both.count - 40))
            await engine.sendRaw(both.suffix(23))
            #expect(await events.next()?.type == "sync")
            #expect(await events.next()?.type == "sync")

            // Each event is read once: a broadcast, a run's end and a call's end.
            let decoder = CountingDecoder()
            let other = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["folders": .array([])]))] }
            await other.holdToNoContract()
            let counted = EngineClient(connection: other, name: "test", version: "1", ask: nil, decoder: decoder)
            _ = try await counted.start()
            let countedStream = await counted.broadcasts()
            decoder.reset()
            await other.broadcast("mail", .object(["folder": .string("f7")]))
            var countedEvents = countedStream.makeAsyncIterator()
            #expect(await countedEvents.next()?.type == "mail")
            #expect(decoder.events == 1, "a broadcast")
            decoder.reset()
            _ = try await counted.run(CommandRequest(command: "x"))
            #expect(decoder.events == 1, "a run's end")
            decoder.reset()
            _ = try await counted.call("mail.folders", as: Folders.self)
            #expect(decoder.events == 1, "a call's end")
        }

        try await step("an unknown event is ignored and a newer protocol is refused") {
            await engine.setScript { request, _ in
                if request.command == "newer" {
                    return [.object(["protocol": .number(2), "type": .string("result"), "job_id": .string("j")])]
                }
                return [.object(["protocol": .number(1), "type": .string("sparkle")]), ScriptedEngine.result()]
            }
            try #expect(await client.run(CommandRequest(command: "x")).type == "result")
            await #expect(throws: ClientError.protocolTooNew) { _ = try await client.run(CommandRequest(command: "newer")) }
        }

        try await step("the settings control travels as sent") {
            await engine.setSettingsAnswer(.object(["value": .bool(false)]))
            let value = try await client.settings("set", key: "focused", value: .bool(false))
            #expect(value["value"]?.bool == false)
            #expect(await engine.settingsRequests.first?["key"]?.string == "focused")
        }

        try await step("the pipe closing ends a call as closed and takes an open question down") {
            let seen = Notes()
            let held = TestGate()
            defer { held.open() }
            await asker.set { _ in
                seen.add("asked")
                await withTaskCancellationHandler { await held.wait() } onCancel: { held.open() }
                seen.add(Task.isCancelled ? "cancelled" : "never cancelled")
                return nil
            }
            engine.hold("slow")
            defer { engine.release("slow") }
            await engine.setScript { _, _ in [ScriptedEngine.result()] }
            let call = Task { try await client.run(CommandRequest(command: "slow")) }
            try await engine.whenHeld("slow")
            await engine.sendRaw(permissionRequest(id: 8))
            try await waitUntilAsync("the handler asked") { !seen.all.isEmpty }
            await engine.close()
            let ended = try await finished(call, "the call")
            #expect(throws: ClientError.closed) { _ = try ended.get() }
            try await waitUntilAsync("the handler ended") { seen.all.count >= 2 }
            #expect(seen.all == ["asked", "cancelled"])
        }
    }

    @Test(.scenario) func theFramerAndTheContract() async throws {
        try await step("lines split anywhere come out whole and in order, the empty ones left out") {
            let sent = [Data("abc".utf8), Data(), Data([0x00, 0xFF]), Data(repeating: 0x78, count: 16), Data("d".utf8)]
            var stream = Data()
            for line in sent { stream += line + Data([0x0A]) }
            let expected = sent.filter { !$0.isEmpty }
            for cut in 0...stream.count {
                var framer = LineFramer(limit: 16)
                let got = try framer.push(stream.prefix(cut)) + framer.push(stream.dropFirst(cut))
                #expect(got == expected, "cut at \(cut)")
            }
            var framer = LineFramer(limit: 16)
            var got: [Data] = []
            for byte in stream { got += try framer.push(Data([byte])) }
            #expect(got == expected)
        }

        try await step("a line over the limit is malformed whole or in pieces, one at the limit passes") {
            var whole = LineFramer(limit: 8)
            #expect(throws: ClientError.malformed) { _ = try whole.push(Data("123456789\n".utf8)) }
            var unended = LineFramer(limit: 8)
            #expect(throws: ClientError.malformed) {
                _ = try unended.push(Data("12345".utf8))
                _ = try unended.push(Data("6789".utf8))
            }
            var atTheLimit = LineFramer(limit: 8)
            #expect((try? atTheLimit.push(Data("12345678\n".utf8))) == [Data("12345678".utf8)])
        }

        try await step("a line at the limit in many pieces is looked through once, not again with every piece") {
            // The framer's own limit and search position are what is measured, not its speed.
            let limit = 1 << 20
            let piece = Data(repeating: 0x61, count: 64 * 1024)
            var framer = LineFramer(limit: limit)
            var sent = 0
            while sent + piece.count < limit {
                try #expect(framer.push(piece).isEmpty)
                sent += piece.count
                #expect(framer.searched == sent)
            }
            let lines = try framer.push(Data([0x0A]))
            #expect(lines.count == 1 && lines.first?.count == sent)
            #expect(framer.searched == 0)
        }

        try await step("the fake refuses what the engine refuses and answers no field the engine lacks") {
            let engine = ScriptedEngine()
            let client = try await started(engine)
            func code(_ request: CommandRequest) async -> String? {
                do throws(ClientError) {
                    return try await client.run(request).type
                } catch {
                    guard case .engine(let code, _, _) = error else { return "\(error)" }
                    return code
                }
            }
            #expect(await code(CommandRequest(command: "mail.search", params: ["querry": "budget"])) == "resolve_failed")
            #expect(await code(CommandRequest(command: "mail.serch")) == "unknown_command")
            #expect(await code(CommandRequest(command: "mail.rows")) == "resolve_failed", "ids is required")
            #expect(await code(CommandRequest(command: "mail.search", params: ["server": "true"])) == "resolve_failed")
            #expect(await code(CommandRequest(command: "mail.search", params: ["query": "budget", "server": "yes"])) == "result")

            let wrong = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["mesages": .array([])]))] }
            let other = try await started(wrong)
            await #expect(throws: ClientError.engine(code: "contract_broken", message: "mail.search's answer carries fields the engine has not: [\"mesages\"]", payload: nil)) {
                _ = try await other.run(CommandRequest(command: "mail.search"))
            }
        }

        try await step("the client decodes only fields the engine sends") {
            let contract = try #require(EngineContract.current)
            #expect(contract.commands["mail.search"] != nil)
            #expect(contract.fields.contains("messages"))
            // The transport's own framing (JSON-RPC and ACP), and what the app keeps for itself (Do Not
            // Disturb in the shared defaults, the phone's own log), is no command's answer.
            let framing: Set<String> = ["Wire.swift", "EngineClient.swift", "EngineConnection.swift", "DoNotDisturb.swift", "PhoneLog.swift"]
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let folder = root.appendingPathComponent("Sources/OutwrightClient")
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" && !framing.contains($0.lastPathComponent) }
            var stray: [String] = []
            var checked = 0
            for file in files {
                let text = try String(contentsOf: file, encoding: .utf8)
                for key in codingKeys(in: text) + decodedProperties(in: text) {
                    checked += 1
                    if !contract.fields.contains(key) { stray.append("\(file.lastPathComponent): \(key)") }
                }
            }
            #expect(checked > 100, "the scan found the client's keys")
            #expect(stray.isEmpty, "keys the engine never sends: \(stray)")
        }
    }
}

/// The client's own handler for a question of no command's, switched by a step.
private actor AskHandlerBox {
    private var handler: @Sendable (EngineAsk) async -> EngineAnswer? = { _ in nil }

    func set(_ handler: @escaping @Sendable (EngineAsk) async -> EngineAnswer?) { self.handler = handler }

    func answer(_ ask: EngineAsk) async -> EngineAnswer? { await handler(ask) }
}

/// The stored properties of every Decodable struct without CodingKeys of its own, which decode
/// by their names.
private func decodedProperties(in text: String) -> [String] {
    var names: [String] = []
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var index = 0
    while index < lines.count {
        let line = lines[index]
        index += 1
        guard line.contains("struct "), line.contains("Decodable") || line.contains("Codable"),
            line.trimmingCharacters(in: .whitespaces).hasSuffix("{")
        else { continue }
        var depth = 1
        var body: [String] = []
        while index < lines.count, depth > 0 {
            let inner = lines[index]
            index += 1
            if depth == 1 { body.append(inner) }
            depth += inner.filter { $0 == "{" }.count - inner.filter { $0 == "}" }.count
        }
        guard !body.contains(where: { $0.contains("CodingKeys") || $0.contains("init(from decoder") }) else { continue }
        for member in body {
            let words = member.trimmingCharacters(in: .whitespaces).split(separator: " ")
            guard let at = words.firstIndex(where: { $0 == "let" || $0 == "var" }), at + 1 < words.count,
                words[..<at].allSatisfy({ ["public", "private", "fileprivate", "internal"].contains($0) }),
                words[at + 1].hasSuffix(":"), !member.contains("{")
            else { continue }
            names.append(String(words[at + 1].dropLast()))
        }
    }
    return names
}

/// The keys of every `enum CodingKeys` in Swift source: a case's raw value, else its name.
private func codingKeys(in text: String) -> [String] {
    var keys: [String] = []
    var rest = Substring(text)
    while let start = rest.range(of: "enum CodingKeys: String, CodingKey {") {
        rest = rest[start.upperBound...]
        guard let end = rest.firstIndex(of: "}") else { break }
        let body = rest[..<end]
        rest = rest[end...]
        for line in body.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("case ") else { continue }
            for entry in trimmed.dropFirst(5).split(separator: ",") {
                let parts = entry.split(separator: "=", maxSplits: 1)
                if parts.count == 2 {
                    keys.append(parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
                } else if let name = parts.first {
                    keys.append(name.trimmingCharacters(in: .whitespaces))
                }
            }
        }
    }
    return keys
}
