// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightUI
import Synchronization
import Testing

@testable import OutwrightMacShell

/// The system's administrator prompt, answering as told and recording what it was asked to run.
final class FakeAdministrator: AdministratorRunning {
    let answer: CommandLineLinks.AdministratorResult
    let asked = Mutex<[String]>([])

    init(answer: CommandLineLinks.AdministratorResult) {
        self.answer = answer
    }

    func run(_ command: String) async -> CommandLineLinks.AdministratorResult {
        asked.withLock { $0.append(command) }
        return answer
    }
}

/// A home in a temporary folder: the app's helper, a `bin` on the path and the app's resources.
struct TemporaryHome {
    let root: URL
    let helper: URL
    let bin: URL
    let resources: URL
    var link: URL { bin.appending(path: "outwright") }
    var links: CommandLineLinks { CommandLineLinks(helper: helper, link: link) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "mac-cl-\(UUID().uuidString)")
        bin = root.appending(path: "bin")
        resources = root.appending(path: "Resources")
        helper = root.appending(path: "Outwright.app/Contents/Helpers/outwright")
        for folder in [bin, resources, helper.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("#!/bin/sh\n".utf8).write(to: helper)
    }

    func remove() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
@Suite struct MacCommandLineAccessTests {
    func access(_ home: TemporaryHome, administrator: FakeAdministrator, opened: Opened = Opened()) -> CommandLineAccess {
        CommandLineAccess(
            links: home.links, administrator: administrator,
            extensionFile: CommandLineAccess.extensionFile(in: home.resources), open: { opened.urls.append($0) })
    }

    @MainActor
    final class Opened {
        var urls: [URL] = []
    }

    @Test func switchingOnWritesThePathLinkAndOffRemovesIt() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let access = access(home, administrator: FakeAdministrator(answer: .done))
        #expect(await access.switchOn() == .done)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: home.link.path) == home.helper.path)
        #expect(await access.switchOff() == .done)
        #expect(!FileManager.default.fileExists(atPath: home.link.path))
    }

    @Test func somethingElseAtThePathIsLeftAlone() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        try Data("mine".utf8).write(to: home.link)
        let access = access(home, administrator: FakeAdministrator(answer: .done))
        #expect(await access.switchOn() == .occupied)
        #expect(try Data(contentsOf: home.link) == Data("mine".utf8))
    }

    @Test func withoutRightsTheOwnerIsAskedAndADeclineShowsTheCommand() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.bin.path)
        let administrator = FakeAdministrator(answer: .declined)
        let outcome = await access(home, administrator: administrator).switchOn()
        #expect(administrator.asked.withLock { $0.count } == 1)
        guard case .showCommand(let command) = outcome else {
            Issue.record("no command shown: \(outcome)")
            return
        }
        #expect(command.contains(home.link.path))
    }

    @Test func withoutRightsTheOwnersYesDoesIt() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.bin.path)
        #expect(await access(home, administrator: FakeAdministrator(answer: .done)).switchOn() == .done)
        let failing = FakeAdministrator(answer: .failed("no"))
        #expect(await access(home, administrator: failing).switchOn() == .failed("no"))
    }

    @Test func theClaudeDesktopEntryOpensWhereTheBuildCarriesIt() async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let opened = Opened()
        let without = access(home, administrator: FakeAdministrator(answer: .done), opened: opened)
        #expect(without.extensionFile == nil)
        without.addToClaudeDesktop()
        #expect(opened.urls.isEmpty)
        let file = home.resources.appending(path: "Outwright.mcpb")
        try Data("bundle".utf8).write(to: file)
        let with = access(home, administrator: FakeAdministrator(answer: .done), opened: opened)
        #expect(with.extensionFile?.path == file.path)
        with.addToClaudeDesktop()
        #expect(opened.urls.map(\.path) == [file.path])
    }

    @Test func aDevelopmentBuildTakesTheLinkFromItsEnvironment() {
        let bundle = URL(fileURLWithPath: "/Applications/Outwright.app", isDirectory: true)
        let other = ["OUTWRIGHT_COMMAND_LINK": "/tmp/bin/outwright"]
        let shipped = CommandLineAccess.links(bundle: bundle, environment: other, overrides: false)
        #expect(shipped.helper.path == "/Applications/Outwright.app/Contents/Helpers/outwright")
        #expect(shipped.link.path != "/tmp/bin/outwright")
        #expect(CommandLineAccess.links(bundle: bundle, environment: other, overrides: true).link.path == "/tmp/bin/outwright")
        let relative = ["OUTWRIGHT_COMMAND_LINK": "bin/outwright"]
        #expect(CommandLineAccess.links(bundle: bundle, environment: relative, overrides: true).link == shipped.link)
    }
}
