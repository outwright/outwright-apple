// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

/// The daemon's confirm window opens for each confirm, also for one that waited before.
@MainActor @Suite struct OwnerConfirmWindowTests {
    func confirm(_ id: String) -> EngineAsk? {
        let json = #"{"id":"\#(id)","kind":"confirm","text":"Send this message?"}"#
        return try? JSONDecoder().decode(EngineAsk.self, from: Data(json.utf8))
    }

    /// Waits until the confirm shown is `id`.
    func shown(_ confirms: OwnerConfirms, _ id: String?, fileID: String = #fileID, line: Int = #line) async throws {
        try await waitUntil("the confirm \(id ?? "none") shown", fileID: fileID, line: line) { confirms.current?.id == id }
    }

    final class Shows {
        var count = 0
    }

    @Test func aConfirmOpensTheWindowAlsoWhenOneWaitedBefore() async throws {
        let confirms = OwnerConfirms()
        let ask = try #require(confirm("q1"))
        let answer = Task { await confirms.ask(ask) }
        try await shown(confirms, "q1")
        let shows = Shows()
        // A window appearing after the confirm came opens it at once, and again for the next.
        OwnerConfirmOpener.connect(confirms) { shows.count += 1 }
        #expect(shows.count == 1)
        let next = try #require(confirm("q2"))
        let second = Task { await confirms.ask(next) }
        try await waitUntil("the second waiting") { confirms.waiting > 0 }
        confirms.answer(allow: true)
        #expect(shows.count == 2)
        confirms.answer(allow: true)
        #expect(try await finished(answer).get() == EngineAnswer(text: "ok"))
        #expect(try await finished(second).get() == EngineAnswer(text: "ok"))
    }

    @Test func withNoConfirmsNothingOpens() {
        let shows = Shows()
        OwnerConfirmOpener.connect(nil) { shows.count += 1 }
        OwnerConfirmOpener.connect(OwnerConfirms()) { shows.count += 1 }
        #expect(shows.count == 0)
    }
}

/// A confirm comes in front of whatever app the owner is in, focused, without making Outwright the
/// active app (#86, #110): the Dock icon asks for attention until the confirms are settled.
@MainActor @Suite struct ConfirmFrontTests {
    final class FakeScreen: ConfirmScreen {
        var steps: [String] = []
        var requests = 0
        var cancelled: [Int] = []
        func present(_ confirms: OwnerConfirms) { steps.append("present") }
        func dismiss() { steps.append("dismiss") }
        func requestAttention() -> Int {
            requests += 1
            return requests
        }
        func cancelAttention(_ request: Int) { cancelled.append(request) }
    }

    func confirm(_ id: String) -> EngineAsk? {
        let json = #"{"id":"\#(id)","kind":"confirm","text":"Send this message?"}"#
        return try? JSONDecoder().decode(EngineAsk.self, from: Data(json.utf8))
    }

    /// Confirms with `ids` asked, the first shown and the rest waiting.
    func asked(_ ids: [String]) async throws -> (OwnerConfirms, [Task<EngineAnswer?, Never>]) {
        let confirms = OwnerConfirms()
        var tasks: [Task<EngineAnswer?, Never>] = []
        for (index, id) in ids.enumerated() {
            let ask = try #require(confirm(id))
            tasks.append(Task { await confirms.ask(ask) })
            try await waitUntil("\(id) asked") { confirms.current != nil && confirms.waiting >= index }
        }
        return (confirms, tasks)
    }

    @Test func showingAConfirmPresentsItAndAsksForAttention() async throws {
        let screen = FakeScreen()
        let front = ConfirmFront(screen: screen)
        let (confirms, _) = try await asked(["q1"])
        front.show(confirms)
        #expect(screen.steps == ["present"])
        #expect(screen.requests == 1)
        confirms.answer(allow: false)
    }

    @Test func theSameConfirmShownAgainIsLeftAsItIs() async throws {
        let screen = FakeScreen()
        let front = ConfirmFront(screen: screen)
        let (confirms, _) = try await asked(["q1"])
        front.show(confirms)
        front.show(confirms)
        #expect(screen.steps == ["present"])
        #expect(screen.requests == 1)
        confirms.answer(allow: false)
    }

    @Test func theNextConfirmIsPresentedAndAsksForAttentionAgain() async throws {
        let screen = FakeScreen()
        let front = ConfirmFront(screen: screen)
        let (confirms, _) = try await asked(["q1", "q2"])
        front.show(confirms)
        confirms.answer(allow: true)
        front.show(confirms)
        #expect(screen.steps == ["present", "present"])
        #expect(screen.requests == 2)
        #expect(screen.cancelled == [1])
        confirms.answer(allow: false)
    }

    @Test func settlingDismissesItAndCancelsTheAttentionRequestOnce() async throws {
        let screen = FakeScreen()
        let front = ConfirmFront(screen: screen)
        let (confirms, _) = try await asked(["q1"])
        front.show(confirms)
        front.settled(confirms)
        #expect(screen.steps == ["present"])
        confirms.answer(allow: true)
        front.settled(confirms)
        front.settled(confirms)
        #expect(screen.steps.last == "dismiss")
        #expect(screen.cancelled == [1])
    }

    @Test func closingItDeniesTheConfirmShownAndShowsTheNext() async throws {
        let confirms = OwnerConfirms()
        let front = ConfirmFront(screen: FakeScreen())
        let ask1 = try #require(confirm("q1"))
        let ask2 = try #require(confirm("q2"))
        let first = Task { await confirms.ask(ask1) }
        try await waitUntil("the first shown") { confirms.current != nil }
        let second = Task { await confirms.ask(ask2) }
        try await waitUntil("the second waiting") { confirms.waiting > 0 }
        front.closeAsked(confirms)
        #expect(try await finished(first).get() == EngineAnswer(text: "cancel"))
        #expect(confirms.current?.id == "q2")
        confirms.answer(allow: true)
        #expect(try await finished(second).get() == EngineAnswer(text: "ok"))
    }
}

/// The setting's switch for the command line: what each outcome shows, and the switch as the link is.
@MainActor @Suite struct CommandLineSwitchTests {
    func toggle(_ home: TemporaryHome, answer: CommandLineLinks.AdministratorResult = .done) -> CommandLineSwitch {
        CommandLineSwitch(access: CommandLineAccess(
            links: home.links, administrator: FakeAdministrator(answer: answer), extensionFile: nil, open: { _ in }))
    }

    @Test func theSwitchShowsTheLinkAsItIs() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let off = toggle(home)
        off.appeared()
        #expect(!off.isOn)
        await off.change(to: true).value
        #expect(off.isOn)
        let other = toggle(home)
        other.appeared()
        #expect(other.isOn)
    }

    @Test func aChangeDisablesTheSwitchUntilItAnswers() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let toggle = toggle(home)
        let change = toggle.change(to: true)
        #expect(toggle.pending)
        await change.value
        #expect(!toggle.pending)
        await toggle.change(to: false).value
        #expect(!toggle.isOn)
        #expect(!FileManager.default.fileExists(atPath: home.link.path))
    }

    @Test func somethingElseAtThePathIsShownAndTheSwitchStaysOff() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        try Data("mine".utf8).write(to: home.link)
        let toggle = toggle(home)
        await toggle.change(to: true).value
        #expect(toggle.occupied)
        #expect(!toggle.isOn)
    }

    @Test func aDeclinedPromptShowsTheCommandAndTheNextChangeClearsIt() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.bin.path)
        let toggle = toggle(home, answer: .declined)
        await toggle.change(to: true).value
        #expect(toggle.command != nil)
        #expect(!toggle.isOn)
        let again = toggle.change(to: true)
        #expect(toggle.command == nil)
        await again.value
    }

    @Test func aFailureIsShownWithItsReason() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.bin.path)
        let toggle = toggle(home, answer: .failed("refused"))
        await toggle.change(to: true).value
        #expect(toggle.failure == "refused")
        #expect(!toggle.isOn)
        #expect(!toggle.occupied && toggle.command == nil)
    }
}
