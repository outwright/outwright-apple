// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// Why the command line's link could not be made or removed.
public enum CommandLineError: Error, Equatable, Sendable {
    /// The owner's rights are not enough. `command` is the shell command that does it, to run with
    /// administrator rights; `terminalCommand` is the same for the owner to run in a terminal.
    case notPermitted(command: String)
    /// Something that is not our link is at the path: it is never replaced or removed.
    case notOurs
    /// The system refused for another reason.
    case failed(String)

    /// What the owner pastes in a terminal to do it by hand.
    public var terminalCommand: String? {
        guard case .notPermitted(let command) = self else { return nil }
        return "sudo /bin/sh -c " + CommandLineLinks.shellQuoted(command)
    }
}

/// The command line's link, `outwright` in a folder on the owner's path, pointing at the helper in
/// the app. Off until the owner switches it on. Only a link to our helper is ever changed: the
/// current one, or one an app that has since moved left (a destination ending in
/// `/Outwright.app/Contents/Helpers/outwright`); anything else at the path is left alone.
public struct CommandLineLinks {
    public let helper: URL
    public let link: URL
    /// Other links on the path a package manager made to the helper (Homebrew's bin, from a cask or
    /// `make mac`): one of them to the helper is the command line on, and switching off removes it.
    public let also: [URL]
    private let files: FileManager

    /// What a link left by an app that was moved ends in.
    static let movedSuffix = "/Outwright.app/Contents/Helpers/outwright"

    public init(helper: URL, link: URL, also: [URL] = [], files: FileManager = .default) {
        self.helper = helper
        self.link = link
        self.also = also
        self.files = files
    }

    /// Whether the link, or one of the others, is there and points at the helper; read from the file
    /// system each time.
    public var isOn: Bool { ownership == .current || !alsoOurs.isEmpty }

    /// The other links that point at the helper.
    private var alsoOurs: [URL] {
        also.filter { (try? files.destinationOfSymbolicLink(atPath: $0.path)) == helper.path }
    }

    private enum Ownership { case absent, current, moved, foreign }

    private var ownership: Ownership {
        if let destination = try? files.destinationOfSymbolicLink(atPath: link.path) {
            if destination == helper.path { return .current }
            return destination.hasSuffix(Self.movedSuffix) ? .moved : .foreign
        }
        return (try? files.attributesOfItem(atPath: link.path)) == nil ? .absent : .foreign
    }

    /// Makes the link, or points the link an earlier place of the app left at this one; one already
    /// pointing here is left as it is.
    public func switchOn() throws(CommandLineError) {
        guard alsoOurs.isEmpty else { return }
        switch ownership {
        case .current: return
        case .foreign: throw .notOurs
        case .absent:
            do {
                try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.createSymbolicLink(at: link, withDestinationURL: helper)
            } catch {
                throw Self.error(error, command: makeCommand)
            }
        case .moved:
            do {
                try files.removeItem(at: link)
                try files.createSymbolicLink(at: link, withDestinationURL: helper)
            } catch {
                throw Self.error(error, command: makeCommand)
            }
        }
    }

    /// Removes the link when it is ours, and the others that point at the helper (no rights needed:
    /// they are in the owner's own Homebrew); nothing there is nothing to do.
    public func switchOff() throws(CommandLineError) {
        for other in alsoOurs {
            try? files.removeItem(at: other)
        }
        switch ownership {
        case .absent: return
        case .foreign: throw .notOurs
        case .current, .moved:
            do {
                try files.removeItem(at: link)
            } catch {
                throw Self.error(error, command: removeCommand)
            }
        }
    }

    /// The shell test that holds only for a link of ours, run as the command runs: `readlink` of the link
    /// is the helper or ends as an earlier place of the app's does.
    private func ours(then action: String) -> String {
        let path = Self.shellQuoted(link.path)
        let here = Self.shellQuoted(helper.path)
        return "case \"$(readlink \(path))\" in \(here)|*\(Self.movedSuffix)) \(action);; *) exit 1;; esac"
    }

    /// The command that makes the link with the rights it needs. Without `-f`, and with `-h`, a link
    /// already at the path is never followed or replaced, but for one of ours that points elsewhere,
    /// which is replaced, the check being made as the command runs.
    var makeCommand: String {
        let folder = Self.shellQuoted(link.deletingLastPathComponent().path)
        let path = Self.shellQuoted(link.path)
        let target = Self.shellQuoted(helper.path)
        let make = "ln -sh \(target) \(path)"
        let replace = ours(then: "ln -shf \(target) \(path)")
        return "mkdir -p \(folder) && if [ -L \(path) ]; then \(replace); else \(make); fi"
    }

    /// The command that removes the link, only while it is ours at the moment it runs.
    var removeCommand: String {
        ours(then: "rm \(Self.shellQuoted(link.path))")
    }

    private static func error(_ error: any Error, command: String) -> CommandLineError {
        let code = error as NSError
        let refusals = [Int(EACCES), Int(EPERM), Int(EROFS)]
        let permission = [NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError, NSFileReadNoPermissionError]
        var posix = code.domain == NSPOSIXErrorDomain ? code.code : nil
        if let underlying = code.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            posix = underlying.code
        }
        if permission.contains(code.code) || posix.map(refusals.contains) == true {
            return .notPermitted(command: command)
        }
        return .failed(code.localizedDescription)
    }

    /// `text` as one word for /bin/sh: in single quotes, a single quote written as `'\''`. Nothing in it
    /// is then expanded or split, whatever it holds.
    public static func shellQuoted(_ text: String) -> String {
        "'" + text.replacing("'", with: "'\\''") + "'"
    }

    /// `text` as an AppleScript string literal: backslash and double quote escaped.
    public static func appleScriptLiteral(_ text: String) -> String {
        "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
    }

    /// How a command run with administrator rights ended.
    public enum AdministratorResult: Equatable, Sendable {
        case done
        /// The owner cancelled the system's prompt.
        case declined
        /// The command ran and failed, or could not run; the reason is shortened and has no control characters.
        case failed(String)
    }

    /// The result from `osascript`'s exit status and what it wrote to its error output: AppleScript error
    /// -128 (ending the message) is the owner cancelling; any other error number is the command failing.
    public static func administratorResult(status: Int32, errorOutput: String) -> AdministratorResult {
        if status == 0 { return .done }
        if errorOutput.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("(-128)") { return .declined }
        let cleaned = String(String.UnicodeScalarView(errorOutput.unicodeScalars.map {
            $0.properties.generalCategory == .control ? " " : $0
        }))
        let reason = cleaned.trimmingCharacters(in: .whitespaces)
        return .failed(String((reason.isEmpty ? "The command failed." : reason).prefix(300)))
    }
}
