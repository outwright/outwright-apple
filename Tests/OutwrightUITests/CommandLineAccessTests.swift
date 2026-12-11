// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The command line's link in a temp directory: only ours is ever made, found or removed.
@Suite struct CommandLineAccessTests {
    /// A folder with a helper in it and a `bin` to link into.
    struct Place {
        let root: URL
        let helper: URL
        let bin: URL
        var link: URL { bin.appending(path: "outwright") }
        var links: CommandLineLinks { CommandLineLinks(helper: helper, link: link) }

        init() throws {
            root = FileManager.default.temporaryDirectory.appending(path: "cl-\(UUID().uuidString)")
            bin = root.appending(path: "bin")
            helper = root.appending(path: "Helpers/outwright")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(
                at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: helper)
        }

        func remove() {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// Homebrew's link to the helper (a cask or `make mac` install) is the command line on: switching on
    /// adds nothing, and switching off removes it too.
    @Test func homebrewsLinkIsOn() throws {
        let place = try Place()
        defer { place.remove() }
        let brew = place.root.appending(path: "homebrew/bin/outwright")
        try FileManager.default.createDirectory(at: brew.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: brew, withDestinationURL: place.helper)
        let links = CommandLineLinks(helper: place.helper, link: place.link, also: [brew])
        #expect(links.isOn)
        try links.switchOn()
        #expect(!FileManager.default.fileExists(atPath: place.link.path))
        try links.switchOff()
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: brew.path)) == nil)
        #expect(!links.isOn)
    }

    /// Something else under Homebrew's name is not ours: it neither counts as on nor is removed.
    @Test func anotherHomebrewOutwrightIsLeftAlone() throws {
        let place = try Place()
        defer { place.remove() }
        let brew = place.root.appending(path: "homebrew/bin/outwright")
        try FileManager.default.createDirectory(at: brew.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("other".utf8).write(to: brew)
        let links = CommandLineLinks(helper: place.helper, link: place.link, also: [brew])
        #expect(!links.isOn)
        try links.switchOn()
        try links.switchOff()
        #expect(try Data(contentsOf: brew) == Data("other".utf8))
    }

    @Test func switchOnLinksTheHelper() throws {
        let place = try Place()
        defer { place.remove() }
        #expect(!place.links.isOn)
        try place.links.switchOn()
        #expect(place.links.isOn)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: place.link.path) == place.helper.path)
    }

    @Test func switchOffRemovesOnlyOurLink() throws {
        let place = try Place()
        defer { place.remove() }
        try place.links.switchOn()
        try place.links.switchOff()
        #expect(!place.links.isOn)
        #expect(!FileManager.default.fileExists(atPath: place.link.path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: place.link.path)) == nil)
        // Off again, with nothing there, is not an error.
        try place.links.switchOff()
    }

    @Test func aForeignFileAtTheLinkIsLeftAlone() throws {
        let place = try Place()
        defer { place.remove() }
        try Data("mine".utf8).write(to: place.link)
        #expect(!place.links.isOn)
        #expect(throws: CommandLineError.notOurs) { try place.links.switchOn() }
        #expect(throws: CommandLineError.notOurs) { try place.links.switchOff() }
        #expect(try Data(contentsOf: place.link) == Data("mine".utf8))
    }

    @Test func aLinkPointingElsewhereIsLeftAlone() throws {
        let place = try Place()
        defer { place.remove() }
        let other = place.root.appending(path: "other")
        try Data().write(to: other)
        try FileManager.default.createSymbolicLink(at: place.link, withDestinationURL: other)
        #expect(!place.links.isOn)
        #expect(throws: CommandLineError.notOurs) { try place.links.switchOn() }
        #expect(throws: CommandLineError.notOurs) { try place.links.switchOff() }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: place.link.path) == other.path)
    }

    @Test func switchOnTwiceMakesOneLink() throws {
        let place = try Place()
        defer { place.remove() }
        try place.links.switchOn()
        try place.links.switchOn()
        #expect(place.links.isOn)
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.bin.path) == ["outwright"])
    }

    @Test func notPermittedReportsTheCommand() throws {
        let place = try Place()
        defer { place.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: place.bin.path)
        var reported: String?
        do {
            try place.links.switchOn()
        } catch {
            if case .notPermitted(let command) = error { reported = command }
        }
        let command = try #require(reported)
        #expect(!place.links.isOn)
        // The command, run with the rights the owner has, makes the link.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.bin.path)
        try CommandLineQuotingTests.run(command)
        #expect(place.links.isOn)
    }

    @Test func aMissingFolderIsMadeWhenTheOwnerMayMakeIt() throws {
        let place = try Place()
        defer { place.remove() }
        let link = place.root.appending(path: "usr/local/bin/outwright")
        let links = CommandLineLinks(helper: place.helper, link: link)
        try links.switchOn()
        #expect(links.isOn)
    }

    /// A place whose link path holds a link to `destination` (made as it is).
    static func place(linkedTo destination: (Place) -> String) throws -> Place {
        let place = try Place()
        try FileManager.default.createSymbolicLink(atPath: place.link.path, withDestinationPath: destination(place))
        return place
    }

    @Test func theMakeCommandNeverFollowsALinkToAFolder() throws {
        let place = try Place()
        defer { place.remove() }
        let folder = place.root.appending(path: "somewhere")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: place.link, withDestinationURL: folder)
        let result = try CommandLineQuotingTests.runWithStatus(place.links.makeCommand)
        #expect(result.status != 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: place.link.path) == folder.path)
    }

    @Test func theRemoveCommandRemovesOurLink() throws {
        let place = try Place()
        defer { place.remove() }
        try place.links.switchOn()
        try CommandLineQuotingTests.run(place.links.removeCommand)
        #expect(!place.links.isOn)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: place.link.path)) == nil)
    }

    @Test func theRemoveCommandLeavesAForeignLinkOrFile() throws {
        let place = try Place()
        defer { place.remove() }
        let command = place.links.removeCommand
        let other = place.root.appending(path: "other")
        try Data().write(to: other)
        try FileManager.default.createSymbolicLink(at: place.link, withDestinationURL: other)
        #expect(try CommandLineQuotingTests.runWithStatus(command).status != 0)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: place.link.path) == other.path)
        try FileManager.default.removeItem(at: place.link)
        try Data("mine".utf8).write(to: place.link)
        #expect(try CommandLineQuotingTests.runWithStatus(command).status != 0)
        #expect(try Data(contentsOf: place.link) == Data("mine".utf8))
    }

    @Test func aLinkReplacedAfterTheCheckIsNotRemoved() throws {
        let place = try Place()
        defer { place.remove() }
        try place.links.switchOn()
        // The command was made while the link was ours; the link is another's by the time it runs.
        let command = place.links.removeCommand
        let other = place.root.appending(path: "other")
        try Data().write(to: other)
        try FileManager.default.removeItem(at: place.link)
        try FileManager.default.createSymbolicLink(at: place.link, withDestinationURL: other)
        _ = try CommandLineQuotingTests.runWithStatus(command)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: place.link.path) == other.path)
    }

    @Test func notPermittedOnSwitchOffCarriesTheRemoveCommand() throws {
        let place = try Place()
        defer { place.remove() }
        try place.links.switchOn()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: place.bin.path)
        var reported: String?
        do { try place.links.switchOff() } catch {
            if case .notPermitted(let command) = error { reported = command }
        }
        let command = try #require(reported)
        #expect(place.links.isOn)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.bin.path)
        try CommandLineQuotingTests.run(command)
        #expect(!place.links.isOn)
    }

    static let moved = "/Users/x/Downloads/Outwright.app/Contents/Helpers/outwright"

    @Test func aMovedAppsLinkIsRepointed() throws {
        let place = try Self.place { _ in Self.moved }
        defer { place.remove() }
        #expect(!place.links.isOn)
        try place.links.switchOn()
        #expect(place.links.isOn)
    }

    @Test func aMovedAppsLinkIsRepointedByTheReportedCommand() throws {
        let place = try Self.place { _ in Self.moved }
        defer { place.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: place.bin.path)
        var reported: String?
        do { try place.links.switchOn() } catch {
            if case .notPermitted(let command) = error { reported = command }
        }
        let command = try #require(reported)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.bin.path)
        try CommandLineQuotingTests.run(command)
        #expect(place.links.isOn)
    }

    @Test func aMovedAppsLinkIsRemoved() throws {
        let place = try Self.place { _ in Self.moved }
        defer { place.remove() }
        try place.links.switchOff()
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: place.link.path)) == nil)
    }

    @Test(arguments: ["/elsewhere/outwright", "/Users/x/NotOutwright.app/Contents/Helpers/outwright"])
    func aLinkToAnotherThingIsUntouched(_ destination: String) throws {
        let place = try Self.place { _ in destination }
        defer { place.remove() }
        #expect(throws: CommandLineError.notOurs) { try place.links.switchOn() }
        #expect(throws: CommandLineError.notOurs) { try place.links.switchOff() }
        _ = try CommandLineQuotingTests.runWithStatus(place.links.removeCommand)
        _ = try CommandLineQuotingTests.runWithStatus(place.links.makeCommand)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: place.link.path) == destination)
    }

    @Test func everyFileSystemCallGoesThroughTheFilesManager() throws {
        let place = try Place()
        defer { place.remove() }
        let files = RecordingFiles()
        let links = CommandLineLinks(helper: place.helper, link: place.link, files: files)
        try links.switchOn()
        #expect(links.isOn)
        try links.switchOff()
        #expect(files.asked.isSuperset(of: [
            "destinationOfSymbolicLink", "attributesOfItem", "createDirectory", "createSymbolicLink", "removeItem"
        ]))
        // What it did, it did through that manager: the link is made and gone again on the real disk.
        #expect(!FileManager.default.fileExists(atPath: place.link.path))
    }
}

/// A file manager that notes which calls it is asked for.
final class RecordingFiles: FileManager, @unchecked Sendable {
    private(set) var asked: Set<String> = []

    override func destinationOfSymbolicLink(atPath path: String) throws -> String {
        asked.insert("destinationOfSymbolicLink")
        return try super.destinationOfSymbolicLink(atPath: path)
    }

    override func attributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
        asked.insert("attributesOfItem")
        return try super.attributesOfItem(atPath: path)
    }

    override func createDirectory(
        at url: URL, withIntermediateDirectories createIntermediates: Bool, attributes: [FileAttributeKey: Any]?
    ) throws {
        asked.insert("createDirectory")
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }

    override func createSymbolicLink(at url: URL, withDestinationURL destURL: URL) throws {
        asked.insert("createSymbolicLink")
        try super.createSymbolicLink(at: url, withDestinationURL: destURL)
    }

    override func removeItem(at URL: URL) throws {
        asked.insert("removeItem")
        try super.removeItem(at: URL)
    }
}

@Suite struct AdministratorResultTests {
    @Test func theOwnerCancellingIsADecline() {
        let result = CommandLineLinks.administratorResult(
            status: 1, errorOutput: "0:46: execution error: User canceled. (-128)\n")
        #expect(result == .declined)
    }

    @Test func aFailedCommandIsAFailureWithItsReason() {
        let result = CommandLineLinks.administratorResult(
            status: 1, errorOutput: "0:90: execution error: ln: /usr/local/bin/outwright: File exists (1)\n")
        guard case .failed(let reason) = result else {
            Issue.record("not a failure: \(result)")
            return
        }
        #expect(!reason.isEmpty)
    }

    @Test func aFailureThatMentionsTheCancelCodeMidTextIsAFailure() {
        let result = CommandLineLinks.administratorResult(
            status: 1, errorOutput: "0:90: execution error: ln: /Users/x/(-128)/outwright: File exists (1)\n")
        guard case .failed = result else {
            Issue.record("not a failure: \(result)")
            return
        }
    }

    @Test func successIsDone() {
        #expect(CommandLineLinks.administratorResult(status: 0, errorOutput: "") == .done)
    }
}

@Suite struct CommandLineQuotingTests {
    /// Runs `command` in /bin/sh and returns what it printed.
    @discardableResult
    static func run(_ command: String) throws -> String {
        try runWithStatus(command).output
    }

    /// Runs `command` in /bin/sh: what it printed and its exit status.
    static func runWithStatus(_ command: String) throws -> (output: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(bytes: data, encoding: .utf8) ?? "", process.terminationStatus)
    }

    @Test(arguments: [
        "/plain/path", "/with space/x", "/it's/x", "/a\"b/x", "/$HOME/x", "/`echo hi`/x", "/a\nb/x", "/a;rm -rf x/x",
        "/back\\slash/x", "/$(echo hi)/x", "/*/x", "'", "''"
    ])
    func aPathNeverEscapesTheQuoting(_ path: String) throws {
        let printed = try Self.run("printf %s \(CommandLineLinks.shellQuoted(path))")
        #expect(printed == path)
    }

    @Test(arguments: ["plain", "with \"quotes\"", "back\\slash", "a\nb", "$x `y` 'z'"])
    func anAppleScriptLiteralHoldsTheTextWhole(_ text: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "return \(CommandLineLinks.appleScriptLiteral(text))"]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let printed = String(bytes: data, encoding: .utf8) ?? ""
        #expect(printed == text + "\n")
    }
}
