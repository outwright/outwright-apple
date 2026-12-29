// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// A folder with a helper in it and a `bin` to link into.
private struct Place {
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
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: helper)
    }

    /// The `bin` as it was made: writable, with nothing in it.
    func reset() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        for name in try FileManager.default.contentsOfDirectory(atPath: bin.path) {
            try FileManager.default.removeItem(at: bin.appending(path: name))
        }
    }

    func lock() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: bin.path)
    }

    func remove() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        try? FileManager.default.removeItem(at: root)
    }

    /// What the link points at, nil where there is none.
    var target: String? { try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) }

    /// The command a switch that was not permitted reports.
    func reported(_ body: () throws -> Void) throws -> String {
        do { try body() } catch let CommandLineError.notPermitted(command) { return command }
        throw CommandLineError.notOurs
    }
}

/// A file manager that notes which calls it is asked for.
private final class RecordingFiles: FileManager, @unchecked Sendable {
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

/// The command line's link as the owner switches it on and off: only ours is ever made, found,
/// repointed or removed, the commands handed to the owner for what is not permitted are safe to
/// run, and nothing is run in a shell as typed. In a temp directory.
@Suite struct CommandLineScenarioTests {
    /// Runs `command` in /bin/sh: what it printed and its exit status.
    private static func run(_ command: String) throws -> (output: String, status: Int32) {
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

    private static let moved = "/Users/x/Downloads/Outwright.app/Contents/Helpers/outwright"

    @Test(.scenario) func theLinkIsOursToMakeFindAndRemoveAndNoOneElses() async throws {
        let place = try Place()
        defer { place.remove() }

        try await step("switching on links the helper once, and off removes only our link, off again is no error") {
            #expect(!place.links.isOn)
            try place.links.switchOn()
            try place.links.switchOn()
            #expect(place.links.isOn && place.target == place.helper.path)
            #expect(try FileManager.default.contentsOfDirectory(atPath: place.bin.path) == ["outwright"])
            try place.links.switchOff()
            #expect(!place.links.isOn && place.target == nil && !FileManager.default.fileExists(atPath: place.link.path))
            try place.links.switchOff()
        }
        try await step("Homebrew's link to the helper is the command line on, and another file under its name is left alone") {
            let brew = place.root.appending(path: "homebrew/bin/outwright")
            try FileManager.default.createDirectory(at: brew.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: brew, withDestinationURL: place.helper)
            let links = CommandLineLinks(helper: place.helper, link: place.link, also: [brew])
            #expect(links.isOn)
            try links.switchOn()
            #expect(!FileManager.default.fileExists(atPath: place.link.path))
            try links.switchOff()
            #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: brew.path)) == nil && !links.isOn)
            try Data("other".utf8).write(to: brew)
            #expect(!links.isOn)
            try links.switchOn()
            try links.switchOff()
            #expect(try Data(contentsOf: brew) == Data("other".utf8))
            try place.reset()
        }
        try await step("a file or link that is not ours at the place is left alone, a moved app's link repointed") {
            try Data("mine".utf8).write(to: place.link)
            #expect(!place.links.isOn)
            #expect(throws: CommandLineError.notOurs) { try place.links.switchOn() }
            #expect(throws: CommandLineError.notOurs) { try place.links.switchOff() }
            #expect(try Data(contentsOf: place.link) == Data("mine".utf8))
            try place.reset()
            let other = place.root.appending(path: "other")
            try Data().write(to: other)
            for destination in [other.path, "/elsewhere/outwright", "/Users/x/NotOutwright.app/Contents/Helpers/outwright"] {
                try FileManager.default.createSymbolicLink(atPath: place.link.path, withDestinationPath: destination)
                #expect(!place.links.isOn)
                #expect(throws: CommandLineError.notOurs) { try place.links.switchOn() }
                #expect(throws: CommandLineError.notOurs) { try place.links.switchOff() }
                _ = try Self.run(place.links.removeCommand)
                _ = try Self.run(place.links.makeCommand)
                #expect(place.target == destination)
                try place.reset()
            }
            try FileManager.default.createSymbolicLink(atPath: place.link.path, withDestinationPath: Self.moved)
            #expect(!place.links.isOn)
            try place.links.switchOn()
            #expect(place.links.isOn)
            try FileManager.default.removeItem(at: place.link)
            try FileManager.default.createSymbolicLink(atPath: place.link.path, withDestinationPath: Self.moved)
            try place.links.switchOff()
            #expect(place.target == nil)
        }
        try await step("a folder that is not writable reports the command that makes or removes the link, safe to run as the owner") {
            try place.lock()
            let make = try place.reported { try place.links.switchOn() }
            #expect(!place.links.isOn)
            try place.reset()
            #expect(try Self.run(make).status == 0)
            #expect(place.links.isOn)
            try place.lock()
            let remove = try place.reported { try place.links.switchOff() }
            #expect(place.links.isOn)
            try place.reset()
            try place.links.switchOn()
            _ = try Self.run(remove)
            #expect(!place.links.isOn)
            try place.reset()
            try FileManager.default.createSymbolicLink(atPath: place.link.path, withDestinationPath: Self.moved)
            try place.lock()
            let repoint = try place.reported { try place.links.switchOn() }
            try place.reset()
            try FileManager.default.createSymbolicLink(atPath: place.link.path, withDestinationPath: Self.moved)
            _ = try Self.run(repoint)
            #expect(place.links.isOn)
            try place.reset()
        }
        try await step("a missing folder is made where the owner may make it") {
            let link = place.root.appending(path: "usr/local/bin/outwright")
            let links = CommandLineLinks(helper: place.helper, link: link)
            try links.switchOn()
            #expect(links.isOn)
        }
        try await step("the make command never follows a link to a folder, and the remove command takes only our link") {
            let folder = place.root.appending(path: "somewhere")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: place.link, withDestinationURL: folder)
            #expect(try Self.run(place.links.makeCommand).status != 0)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty && place.target == folder.path)
            try place.reset()
            try place.links.switchOn()
            let command = place.links.removeCommand
            #expect(try Self.run(command).status == 0)
            #expect(!place.links.isOn && place.target == nil)
            let other = place.root.appending(path: "other")
            try FileManager.default.createSymbolicLink(at: place.link, withDestinationURL: other)
            #expect(try Self.run(command).status != 0 && place.target == other.path)
            try FileManager.default.removeItem(at: place.link)
            try Data("mine".utf8).write(to: place.link)
            #expect(try Self.run(command).status != 0)
            #expect(try Data(contentsOf: place.link) == Data("mine".utf8))
            try place.reset()
            // The command was made while the link was ours; it is another's by the time it runs.
            try place.links.switchOn()
            let stale = place.links.removeCommand
            try FileManager.default.removeItem(at: place.link)
            try FileManager.default.createSymbolicLink(at: place.link, withDestinationURL: other)
            _ = try Self.run(stale)
            #expect(place.target == other.path)
            try place.reset()
        }
        try await step("every file system call goes through the files manager it was given") {
            let files = RecordingFiles()
            let links = CommandLineLinks(helper: place.helper, link: place.link, files: files)
            try links.switchOn()
            #expect(links.isOn)
            try links.switchOff()
            #expect(files.asked.isSuperset(of: [
                "destinationOfSymbolicLink", "attributesOfItem", "createDirectory", "createSymbolicLink", "removeItem"
            ]))
            #expect(!FileManager.default.fileExists(atPath: place.link.path))
        }
    }

    @Test(.scenario) func theOwnersAnswerAndTheQuotingAreSafe() async throws {
        try await step("the owner cancelling is a decline, a failed command a failure with its reason, success done") {
            #expect(CommandLineLinks.administratorResult(status: 1, errorOutput: "0:46: execution error: User canceled. (-128)\n") == .declined)
            let failed = CommandLineLinks.administratorResult(
                status: 1, errorOutput: "0:90: execution error: ln: /usr/local/bin/outwright: File exists (1)\n")
            guard case .failed(let reason) = failed else {
                Issue.record("not a failure: \(failed)")
                return
            }
            #expect(!reason.isEmpty)
            let mid = CommandLineLinks.administratorResult(
                status: 1, errorOutput: "0:90: execution error: ln: /Users/x/(-128)/outwright: File exists (1)\n")
            if case .failed = mid {} else { Issue.record("a cancel code mid-text is a failure: \(mid)") }
            #expect(CommandLineLinks.administratorResult(status: 0, errorOutput: "") == .done)
        }
        try await step("a path never escapes the shell quoting") {
            let paths = [
                "/plain/path", "/with space/x", "/it's/x", "/a\"b/x", "/$HOME/x", "/`echo hi`/x", "/a\nb/x", "/a;rm -rf x/x",
                "/back\\slash/x", "/$(echo hi)/x", "/*/x", "'", "''"
            ]
            let command = paths.map { "printf %s \(CommandLineLinks.shellQuoted($0)); printf '\\001'" }.joined(separator: "; ")
            let printed = try Self.run(command).output.split(separator: "\u{1}", omittingEmptySubsequences: false).dropLast()
            #expect(printed.map(String.init) == paths)
        }
        try await step("an AppleScript literal holds the text whole") {
            let texts = ["plain", "with \"quotes\"", "back\\slash", "a\nb", "$x `y` 'z'"]
            let literals = texts.map(CommandLineLinks.appleScriptLiteral).joined(separator: " & (ASCII character 1) & ")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", "return \(literals)"]
            let out = Pipe()
            process.standardOutput = out
            try process.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let printed = String(bytes: data, encoding: .utf8) ?? ""
            #expect(printed == texts.joined(separator: "\u{1}") + "\n")
        }
    }
}
