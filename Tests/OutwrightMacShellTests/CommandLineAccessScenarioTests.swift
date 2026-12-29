// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

/// A confirm window the test looks through: what was presented, dismissed and asked for.
@MainActor
private final class FakeScreen: ConfirmScreen {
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

@MainActor
private final class Shows {
    var count = 0
}

/// The command line's link in the Mac app, its switch in Settings, and the daemon's confirm window.
@MainActor
@Suite struct CommandLineAccessScenarioTests {
    func access(
        _ home: TemporaryHome, answer: CommandLineLinks.AdministratorResult = .done, bundle: Bool = false,
        opened: @escaping @MainActor (URL) -> Void = { _ in }
    ) -> (CommandLineAccess, FakeAdministrator) {
        let administrator = FakeAdministrator(answer: answer)
        let access = CommandLineAccess(
            links: home.links, administrator: administrator,
            extensionFile: bundle ? CommandLineAccess.extensionFile(in: home.resources) : nil, open: opened)
        return (access, administrator)
    }

    /// The `bin` as it was made: writable, with nothing in it.
    func reset(_ home: TemporaryHome) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.bin.path)
        try? FileManager.default.removeItem(at: home.link)
    }

    func lock(_ home: TemporaryHome) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.bin.path)
    }

    func confirm(_ id: String) throws -> EngineAsk {
        let json = #"{"id":"\#(id)","kind":"confirm","text":"Send this message?"}"#
        return try JSONDecoder().decode(EngineAsk.self, from: Data(json.utf8))
    }

    @Test(.scenario) func theLinkTheSwitchAndTheConfirmWindow() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }

        try await step("off, no link exists, and the switch shows the link as it is") {
            let (access, _) = access(home)
            let off = CommandLineSwitch(access: access)
            off.appeared()
            #expect(!off.isOn)
            #expect(!FileManager.default.fileExists(atPath: home.link.path))
        }

        try await step("switching on writes the link to the helper, off removes it") {
            let (access, _) = access(home)
            let toggle = CommandLineSwitch(access: access)
            #expect(await access.switchOn() == .done)
            try #expect(FileManager.default.destinationOfSymbolicLink(atPath: home.link.path) == home.helper.path)
            let other = CommandLineSwitch(access: self.access(home).0)
            other.appeared()
            #expect(other.isOn)
            #expect(await access.switchOff() == .done)
            #expect(!FileManager.default.fileExists(atPath: home.link.path))
            _ = toggle
        }

        try await step("a change disables the switch until it answers") {
            let toggle = CommandLineSwitch(access: access(home).0)
            let change = toggle.change(to: true)
            #expect(toggle.pending)
            _ = try await finished(change, "the switch on")
            #expect(!toggle.pending)
            #expect(toggle.isOn)
            _ = try await finished(toggle.change(to: false), "the switch off")
            #expect(!toggle.isOn)
            #expect(!FileManager.default.fileExists(atPath: home.link.path))
        }

        try await step("something else at the path is left alone, shown, and the switch stays off") {
            try Data("mine".utf8).write(to: home.link)
            let (access, _) = access(home)
            #expect(await access.switchOn() == .occupied)
            try #expect(Data(contentsOf: home.link) == Data("mine".utf8))
            let toggle = CommandLineSwitch(access: access)
            _ = try await finished(toggle.change(to: true), "the switch on")
            #expect(toggle.occupied)
            #expect(!toggle.isOn)
            try reset(home)
        }

        try await step("without rights the owner is asked; a decline shows the command and the next change clears it") {
            try lock(home)
            let (access, administrator) = access(home, answer: .declined)
            let outcome = await access.switchOn()
            #expect(administrator.asked.withLock { $0.count } == 1)
            guard case .showCommand(let command) = outcome else {
                Issue.record("no command shown: \(outcome)")
                return
            }
            #expect(command.contains(home.link.path))
            let toggle = CommandLineSwitch(access: access)
            _ = try await finished(toggle.change(to: true), "the switch on")
            #expect(toggle.command != nil)
            #expect(!toggle.isOn)
            let again = toggle.change(to: true)
            #expect(toggle.command == nil)
            _ = try await finished(again, "the switch on again")
        }

        try await step("without rights the owner's yes does it, and a failure is shown with its reason") {
            try lock(home)
            #expect(await access(home, answer: .done).0.switchOn() == .done)
            #expect(await access(home, answer: .failed("no")).0.switchOn() == .failed("no"))
            let toggle = CommandLineSwitch(access: access(home, answer: .failed("refused")).0)
            _ = try await finished(toggle.change(to: true), "the switch on")
            #expect(toggle.failure == "refused")
            #expect(!toggle.isOn)
            #expect(!toggle.occupied && toggle.command == nil)
            try reset(home)
        }

        try await step("the Claude desktop entry opens where the build carries it") {
            let opened = Mutex<[URL]>([])
            let without = access(home, opened: { url in opened.withLock { $0.append(url) } }).0
            #expect(without.extensionFile == nil)
            without.addToClaudeDesktop()
            #expect(opened.withLock { $0 }.isEmpty)
            let file = home.resources.appending(path: "Outwright.mcpb")
            try Data("bundle".utf8).write(to: file)
            let with = access(home, bundle: true, opened: { url in opened.withLock { $0.append(url) } }).0
            #expect(with.extensionFile?.path == file.path)
            with.addToClaudeDesktop()
            #expect(opened.withLock { $0 }.map(\.path) == [file.path])
        }

        try await step("a development build takes the link from its environment, a shipped one never") {
            let bundle = URL(fileURLWithPath: "/Applications/Outwright.app", isDirectory: true)
            let other = ["OUTWRIGHT_COMMAND_LINK": "/tmp/bin/outwright"]
            let shipped = CommandLineAccess.links(bundle: bundle, environment: other, overrides: false)
            #expect(shipped.helper.path == "/Applications/Outwright.app/Contents/Helpers/outwright")
            #expect(shipped.link.path != "/tmp/bin/outwright")
            #expect(CommandLineAccess.links(bundle: bundle, environment: other, overrides: true).link.path == "/tmp/bin/outwright")
            let relative = ["OUTWRIGHT_COMMAND_LINK": "bin/outwright"]
            #expect(CommandLineAccess.links(bundle: bundle, environment: relative, overrides: true).link == shipped.link)
        }

        try await step("a confirm is presented with an attention request once, and the next one asks again") {
            let screen = FakeScreen()
            let front = ConfirmFront(screen: screen)
            let confirms = OwnerConfirms()
            let first = try confirm("q1")
            let second = try confirm("q2")
            let firstAnswer = Task { await confirms.ask(first) }
            try await waitUntil("q1 shown") { confirms.current?.id == "q1" }
            front.show(confirms)
            front.show(confirms)
            #expect(screen.steps == ["present"])
            #expect(screen.requests == 1)

            let secondAnswer = Task { await confirms.ask(second) }
            try await waitUntil("q2 waiting") { confirms.waiting > 0 }
            confirms.answer(allow: true)
            front.show(confirms)
            #expect(screen.steps == ["present", "present"])
            #expect(screen.requests == 2)
            #expect(screen.cancelled == [1])
            try #expect(await finished(firstAnswer).get() == EngineAnswer(text: "ok"))

            // Settled: dismissed, and the attention request cancelled once.
            front.settled(confirms)
            confirms.answer(allow: true)
            front.settled(confirms)
            front.settled(confirms)
            #expect(screen.steps.last == "dismiss")
            #expect(screen.cancelled == [1, 2])
            try #expect(await finished(secondAnswer).get() == EngineAnswer(text: "ok"))
        }

        try await step("closing a confirm denies it and shows the next, and a confirm that waited before still opens the window") {
            let confirms = OwnerConfirms()
            let front = ConfirmFront(screen: FakeScreen())
            let first = Task { await confirms.ask(try confirm("q1")) }
            try await waitUntil("the first shown") { confirms.current != nil }
            let second = Task { await confirms.ask(try confirm("q2")) }
            try await waitUntil("the second waiting") { confirms.waiting > 0 }
            front.closeAsked(confirms)
            try #expect(await finished(first).get() == EngineAnswer(text: "cancel"))
            #expect(confirms.current?.id == "q2")

            // A window appearing after the confirm came opens it at once, and again for the next.
            let shows = Shows()
            OwnerConfirmOpener.connect(confirms) { shows.count += 1 }
            #expect(shows.count == 1)
            confirms.answer(allow: true)
            try #expect(await finished(second).get() == EngineAnswer(text: "ok"))

            // With no confirms nothing opens.
            OwnerConfirmOpener.connect(nil) { shows.count += 1 }
            OwnerConfirmOpener.connect(OwnerConfirms()) { shows.count += 1 }
            #expect(shows.count == 1)
        }
    }
}
