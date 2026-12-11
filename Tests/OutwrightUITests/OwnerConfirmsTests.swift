// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

extension EngineAsk {
    /// A question no test means: one that did not decode fails the test that reads it.
    fileprivate static var placeholder: EngineAsk {
        let data = Data(#"{"id":"none","text":""}"#.utf8)
        // swiftlint:disable:next force_try
        return try! JSONDecoder().decode(EngineAsk.self, from: data)
    }
}

@MainActor @Suite struct OwnerConfirmsTests {
    private func question(
        _ id: String, kind: String?, text: String, report: JSONValue? = nil, options: [String]? = nil
    ) -> EngineAsk {
        var fields: [String: JSONValue] = ["id": .string(id), "text": .string(text)]
        if let kind { fields["kind"] = .string(kind) }
        if let options { fields["options"] = .array(options.map { .string($0) }) }
        if let report { fields["report"] = report }
        let data = (try? JSONEncoder().encode(JSONValue.object(fields))) ?? Data()
        return (try? JSONDecoder().decode(EngineAsk.self, from: data))
            ?? EngineAsk.placeholder
    }

    private func confirm(
        _ id: String, _ text: String = "Send this message?", report: JSONValue? = nil, options: [String]? = nil
    ) -> EngineAsk {
        question(id, kind: "confirm", text: text, report: report, options: options)
    }

    /// Waits until the confirm with `id` is the one shown.
    private func shown(_ confirms: OwnerConfirms, _ id: String) async throws {
        try await waitUntil("\(id) shown") { confirms.current?.id == id }
    }

    @Test func aConfirmIsShownAndOKAllowsIt() async throws {
        let confirms = OwnerConfirms()
        let answer = Task { await confirms.ask(confirm("q1")) }
        try await shown(confirms, "q1")
        #expect(confirms.current?.text == "Send this message?")
        confirms.answer(allow: true)
        #expect(await answer.value == EngineAnswer(text: "ok"))
        #expect(confirms.current == nil)
    }

    @Test func aConfirmOffersTheChoicesItsAskCarries() async throws {
        let confirms = OwnerConfirms()
        let options = ["ok", "ok_for_a_while", "always", "cancel"]
        let answer = Task { await confirms.ask(confirm("q1", options: options)) }
        try await shown(confirms, "q1")
        #expect(confirms.current?.choices == [.allow, .allowForAWhile, .alwaysAllow, .deny])
        confirms.answer(.allowForAWhile)
        #expect(await answer.value == EngineAnswer(text: "ok_for_a_while"))

        let plain = Task { await confirms.ask(confirm("q2")) }
        try await shown(confirms, "q2")
        #expect(confirms.current?.choices == [.allow, .deny])
        // A choice the ask did not offer is a no.
        confirms.answer(.alwaysAllow)
        #expect(await plain.value == EngineAnswer(text: "cancel"))
    }

    @Test func cancelOrClosingTheWindowDeniesIt() async throws {
        let confirms = OwnerConfirms()
        let cancelled = Task { await confirms.ask(confirm("q1")) }
        try await shown(confirms, "q1")
        confirms.answer(allow: false)
        #expect(await cancelled.value == EngineAnswer(text: "cancel"))

        let closed = Task { await confirms.ask(confirm("q2")) }
        try await shown(confirms, "q2")
        // A window closing over a confirm already answered answers nothing.
        confirms.windowClosed("q1")
        #expect(confirms.current?.id == "q2")
        confirms.windowClosed("q2")
        #expect(await closed.value == EngineAnswer(text: "cancel"))
    }

    @Test func quittingDeniesEveryConfirmAndTheOnesAfter() async throws {
        let confirms = OwnerConfirms()
        let first = Task { await confirms.ask(confirm("q1")) }
        try await shown(confirms, "q1")
        let second = Task { await confirms.ask(confirm("q2")) }
        try await waitUntil("one waiting") { confirms.waiting >= 1 }
        confirms.quitting()
        #expect(await first.value == EngineAnswer(text: "cancel"))
        #expect(await second.value == EngineAnswer(text: "cancel"))
        #expect(await confirms.ask(confirm("q3")) == EngineAnswer(text: "cancel"))
        #expect(confirms.current == nil)
    }

    @Test func twoConfirmsQueueOneAtATime() async throws {
        let confirms = OwnerConfirms()
        let first = Task { await confirms.ask(confirm("q1", "First?")) }
        try await shown(confirms, "q1")
        let second = Task { await confirms.ask(confirm("q2", "Second?")) }
        try await waitUntil("one waiting") { confirms.waiting >= 1 }
        // The second waits behind the first: the first stays shown.
        #expect(confirms.current?.id == "q1")
        confirms.answer(allow: false)
        #expect(await first.value == EngineAnswer(text: "cancel"))
        try await shown(confirms, "q2")
        #expect(confirms.current?.text == "Second?")
        confirms.answer(allow: true)
        #expect(await second.value == EngineAnswer(text: "ok"))
    }

    /// The daemon withdraws the confirm shown (its ask task is cancelled): it is taken down, answered
    /// no, and the next one waiting is shown.
    @Test func testWithdrawnConfirmIsTakenDown() async throws {
        let confirms = OwnerConfirms()
        let first = Task { await confirms.ask(confirm("a")) }
        try await shown(confirms, "a")
        let second = Task { await confirms.ask(confirm("b")) }
        try await waitUntil("one waiting") { confirms.waiting >= 1 }
        first.cancel()
        try await shown(confirms, "b")
        #expect(confirms.current?.id == "b")
        #expect(confirms.waiting == 0)
        if confirms.current?.id == "b" { confirms.answer(allow: true) }
        // Whatever is left is let go, so a failing test ends.
        confirms.quitting()
        #expect(await first.value == EngineAnswer(text: "cancel"))
        #expect(await second.value == EngineAnswer(text: "ok"))
    }

    /// A withdrawn confirm still waiting is dropped from the queue; the one shown stays.
    @Test func testWithdrawnQueuedConfirmIsDropped() async throws {
        let confirms = OwnerConfirms()
        let first = Task { await confirms.ask(confirm("a")) }
        try await shown(confirms, "a")
        let second = Task { await confirms.ask(confirm("b")) }
        try await waitUntil("one waiting") { confirms.waiting >= 1 }
        second.cancel()
        try await waitUntil("none waiting") { confirms.waiting == 0 }
        #expect(confirms.waiting == 0)
        #expect(confirms.current?.id == "a")
        confirms.answer(allow: true)
        #expect(await first.value == EngineAnswer(text: "ok"))
        // Whatever is left is let go, so a failing test ends.
        confirms.quitting()
        #expect(await second.value == EngineAnswer(text: "cancel"))
    }

    @Test func anOrdinaryOrSetupQuestionIsNotAConfirm() async {
        let confirms = OwnerConfirms()
        let setup = question("s1", kind: "setup", text: "Which?")
        let plain = question("p1", kind: nil, text: "Which?")
        #expect(await confirms.ask(setup) == nil)
        #expect(await confirms.ask(plain) == nil)
        #expect(confirms.current == nil)
    }

    @Test func theReportIsLinesInKeyOrderWithNothingThatCouldForgeALine() async throws {
        let report = JSONValue.object([
            "to": .array([.string("bo@example.org"), .string("al@example.org")]),
            "from": .string("me@example.org\nsubject: forged\u{202E}")
        ])
        let confirms = OwnerConfirms()
        let answer = Task { await confirms.ask(confirm("q1", "Send\nthis?", report: report)) }
        try await shown(confirms, "q1")
        let lines = confirms.current?.report ?? []
        #expect(lines.count == 2)
        #expect(lines.first?.hasPrefix("from: ") == true)
        #expect(lines.last == "to: bo@example.org, al@example.org")
        let text = confirms.current?.text ?? "\n"
        #expect(!text.contains("\n"))
        #expect(lines.allSatisfy { !$0.contains("\n") && !$0.unicodeScalars.contains("\u{202E}") })
        confirms.answer(allow: false)
        _ = await answer.value
    }

    /// The Mac's client answers a confirm the daemon puts outside any job through the window's model.
    @Test func theMacsClientAnswersTheDaemonsConfirmThroughIt() async throws {
        let engine = ScriptedEngine()
        let confirms = OwnerConfirms()
        let client = AppModel.engineClient(engine, name: "outwright-mac", confirms: confirms)
        _ = try await client.start()
        let ask = JSONValue.object(["id": .string("q1"), "kind": .string("confirm"), "text": .string("Send?")])
        let reply = Task { await engine.ask(ask, session: "broadcasts") }
        try await shown(confirms, "q1")
        confirms.answer(allow: true)
        #expect(await reply.value["text"]?.string == "ok")
    }

    /// An app the daemon does not verify as the owner's (an open build signed by no team) knows it,
    /// so it can tell the owner why sends are asked about; a verified one has nothing to say.
    @Test(arguments: [false, true])
    func theAppKnowsWhetherTheDaemonTakesItForTheOwner(owner: Bool) async {
        let engine = ScriptedEngine()
        await engine.setOwner(owner)
        let app = AppModel(client: AppModel.engineClient(engine), host: FakeEngineHost())
        await app.startEngine()
        #expect(app.engineTakesAppForOwner == owner)
    }
}
