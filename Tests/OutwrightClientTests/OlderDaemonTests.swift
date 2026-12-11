// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

private func started(_ engine: ScriptedEngine) async throws -> EngineClient {
    let client = EngineClient(connection: engine, name: "test", version: "1")
    _ = try await client.start()
    return client
}

private func rowJSON(_ id: String, date: String = "2026-11-02T09:00:00Z") -> JSONValue {
    .object([
        "id": .string(id), "thread": .string("t1"), "account": .string("a"), "folder": .string("f1"),
        "date": .string(date), "from": .object(["email": .string("bo@example.org")]), "subject": .string("Hej")
    ])
}

/// A daemon of the same major from before the params `missing` (by command): its catalog, the
/// contract's, lists none of them, and it refuses each as the engine refuses a param it takes none
/// of. Every command it takes answers `answer`.
private func olderDaemon(
    without missing: [String: Set<String>], answer: @escaping @Sendable (CommandRequest) -> JSONValue
) async throws -> ScriptedEngine {
    let contract = try #require(EngineContract.current)
    let catalog = JSONValue.object(["commands": .array(contract.commands.values.map { command in
        .object([
            "name": .string(command.name),
            "params": .array(command.params.filter { !(missing[command.name] ?? []).contains($0.name) }.map {
                .object(["name": .string($0.name), "kind": .string($0.kind)])
            })
        ])
    })])
    let engine = ScriptedEngine { request, _ in
        if request.command == "commands" { return [ScriptedEngine.result(catalog)] }
        if let name = request.params.keys.first(where: { (missing[request.command] ?? []).contains($0) }) {
            return [ScriptedEngine.error("resolve_failed", "\(request.command) takes no param \(name)")]
        }
        return [ScriptedEngine.result(answer(request))]
    }
    await engine.holdToNoContract()
    return engine
}

/// Whether an error is the client's refusal of what the daemon can't take as asked.
private func refused(_ error: any Error) -> Bool {
    guard case let .engine(code, _, _) = error as? ClientError else { return false }
    return code == "resolve_failed"
}

private let structuredSearch: Set<String> = ["text", "people", "direction", "unread", "flagged", "attachment", "before"]

/// A newer app against an older daemon of the same major works out what the daemon takes from its
/// catalog (protocol.md, Build versions) and asks in the old form what it would refuse in the new.
@Suite struct OlderDaemonTests {
    /// Before `opened`, a thread is asked for whole: all its messages show.
    @Test func aThreadIsAskedForWhole() async throws {
        let engine = try await olderDaemon(without: ["mail.thread": ["opened"]]) { _ in
            .object(["messages": .array([rowJSON("m1"), rowJSON("m2")])])
        }
        let client = try await started(engine)
        let rows = try await client.thread("t1", opened: "m1")
        #expect(rows.map(\.id) == ["m1", "m2"])
        #expect(await engine.commands.filter { $0.command == "mail.thread" }.map(\.params) == [["thread": "t1"]])
    }

    /// Before the structured params, a search is asked in the search language: the words, each one
    /// that would read as a key quoted, and the filters as keys.
    @Test func aSearchIsAskedInTheSearchLanguage() async throws {
        let engine = try await olderDaemon(without: ["mail.search": structuredSearch, "mail.files": structuredSearch]) {
            request in
            request.command == "mail.files" ? .object(["files": .array([])]) : .object(["messages": .array([rowJSON("m1")])])
        }
        let client = try await started(engine)
        let ask = MailSearchAsk(
            text: "budget 10:30 -draft", unread: true, attachment: true,
            before: Date(timeIntervalSince1970: 1_793_000_000))
        let page = try await client.search(ask, limit: 20, server: true)
        #expect(page.rows.map(\.id) == ["m1"])
        _ = try await client.files(ask, limit: 5)
        let asked = await engine.commands.filter { $0.command != "commands" }
        #expect(asked.map(\.params) == [
            ["query": "budget \"10:30\" \"-draft\" is:unread has:attachment before:2026-10-26", "limit": "20", "server": "yes"],
            ["query": "budget \"10:30\" \"-draft\" is:unread has:attachment before:2026-10-26", "limit": "5"]
        ])
    }

    /// The search language has no "or": a person's mail is asked once per address and direction,
    /// and what each finds is put together newest first, each message once, up to the limit.
    @Test func aPersonsMailIsAskedOncePerAddress() async throws {
        let engine = try await olderDaemon(without: ["mail.search": structuredSearch, "mail.files": structuredSearch]) {
            request in
            let query = request.params["query"] ?? ""
            if request.command == "mail.files" {
                let file = JSONValue.object([
                    "message": rowJSON("m1"), "index": .number(0), "name": .string("a.pdf"), "type": .string("application/pdf"),
                    "size": .number(3)
                ])
                return .object(["files": .array(query.hasPrefix("from:") ? [file] : [])])
            }
            let rows = query.hasPrefix("from:\"bo@") ? [rowJSON("m1", date: "2026-11-02T09:00:00Z")]
                : query.hasPrefix("to:\"bo@") ? [rowJSON("m2", date: "2026-11-03T09:00:00Z"), rowJSON("m1")]
                : [rowJSON("m3", date: "2026-11-01T09:00:00Z")]
            return .object(["messages": .array(rows)])
        }
        let client = try await started(engine)
        let page = try await client.search(
            MailSearchAsk(text: "plan", people: ["bo@example.org", "eva@example.org"]), limit: 2)
        #expect(page.rows.map(\.id) == ["m2", "m1"])
        #expect(page.next == nil)
        let queries = await engine.commands.filter { $0.command == "mail.search" }.compactMap { $0.params["query"] }
        #expect(Set(queries) == [
            "from:\"bo@example.org\" plan", "to:\"bo@example.org\" plan",
            "from:\"eva@example.org\" plan", "to:\"eva@example.org\" plan"
        ])
        let files = try await client.files(MailSearchAsk(people: ["bo@example.org"], direction: .from))
        #expect(files.map(\.name) == ["a.pdf"])
        #expect(await engine.commands.filter { $0.command == "mail.files" }.compactMap { $0.params["query"] }
            == ["from:\"bo@example.org\""])
    }

    /// A daemon from before the compose editor's HTML (its `mail.compose` answering no
    /// `signature_html`) takes a formatted message all the same, as `html`.
    @Test func anOlderDaemonTakesAFormattedMessage() async throws {
        let engine = try await olderDaemon(without: [:]) { _ in .object(["draft": .string("m9"), "sent": .bool(false)]) }
        let client = try await started(engine)
        let answer = try await client.write(WriteRequest(kind: .new, to: [MailAddress(email: "bo@example.org")],
            html: "<p>Hej <b>Bo</b></p>", send: true))
        #expect(answer.draft == "m9")
        let sent = try #require(await engine.commands.last(where: { $0.command == "mail.write" }))
        #expect(sent.params["html"] == "<p>Hej <b>Bo</b></p>")
        #expect(sent.params["text"] == nil)
    }

    /// The search language says "read" for unread no; it has no "not flagged" or "without
    /// attachments", so such a search is refused rather than asked without them.
    @Test func aSearchForNoIsAskedOrRefused() async throws {
        let engine = try await olderDaemon(without: ["mail.search": structuredSearch, "mail.files": structuredSearch]) {
            request in
            request.command == "mail.files" ? .object(["files": .array([])]) : .object(["messages": .array([])])
        }
        let client = try await started(engine)
        _ = try await client.search(MailSearchAsk(text: "plan", unread: false))
        #expect(await engine.commands.filter { $0.command == "mail.search" }.map(\.params)
            == [["query": "plan is:read"]])
        for ask in [MailSearchAsk(text: "plan", flagged: false), MailSearchAsk(text: "plan", attachment: false)] {
            await #expect {
                _ = try await client.search(ask)
            } throws: { refused($0) }
            await #expect {
                _ = try await client.files(ask)
            } throws: { refused($0) }
        }
        #expect(await engine.commands.filter { $0.command == "mail.search" }.count == 1)
        #expect(await engine.commands.filter { $0.command == "mail.files" }.isEmpty)
    }

    /// Before `rule_parts`, a rule the owner chose can't be written: the save is refused before
    /// anything is asked, so nothing is saved without it; a rule kept as it came still goes as text.
    @Test func aChosenRuleIsNotSavedWithoutIt() async throws {
        let engine = try await olderDaemon(
            without: ["calendar.save": ["rule_parts"], "calendar.rule_check": ["rule_parts"]]
        ) { _ in .object(["id": .string("e9")]) }
        let client = try await started(engine)
        let start = EditTime.day(year: 2026, month: 11, day: 20)
        let chosen = EventSave(
            calendar: "k1", title: "Planning", start: start, end: start, ruleParts: RecurrenceRule(freq: .weekly))
        await #expect(throws: ClientError.self) { try await client.save(chosen) }
        #expect(try await client.ruleHolds(calendar: "k1", rule: RecurrenceRule(freq: .weekly), start: start))
        let kept = EventSave(calendar: "k1", title: "Planning", start: start, end: start, rule: "FREQ=DAILY")
        #expect(try await client.save(kept) == "e9")
        let asked = await engine.commands.filter { $0.command != "commands" }
        #expect(asked.map(\.command) == ["calendar.save"])
        #expect(asked.first?.params["rule"] == "FREQ=DAILY")
    }
}
