// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import AppKit
public import Foundation
public import OutwrightUI

/// Runs a shell command with administrator rights after the system's prompt.
public protocol AdministratorRunning: Sendable {
    func run(_ command: String) async -> CommandLineLinks.AdministratorResult
}

/// The system's prompt, through `osascript`, off the main actor so the window stays alive while the
/// prompt is up. The command is built from the link and helper paths only, each shell-quoted.
public struct OsascriptAdministrator: AdministratorRunning {
    public init() {}

    public func run(_ command: String) async -> CommandLineLinks.AdministratorResult {
        let source = "do shell script \(CommandLineLinks.appleScriptLiteral(command)) with administrator privileges"
        return await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source]
            let errors = Pipe()
            process.standardError = errors
            process.standardOutput = FileHandle.nullDevice
            do { try process.run() } catch { return .failed(error.localizedDescription) }
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return CommandLineLinks.administratorResult(
                status: process.terminationStatus, errorOutput: String(bytes: data, encoding: .utf8) ?? "")
        }.value
    }
}

/// The command line's link for this app: `/usr/local/bin/outwright` to the bundle's helper. Writing
/// there takes administrator rights on most Macs: the owner is asked once, with the system's own
/// prompt; when they decline, the command to run by hand is shown instead. And the bundled Claude
/// Desktop extension, which Claude Desktop installs when it is opened.
@MainActor
public struct CommandLineAccess {
    /// What a switch came to.
    public enum Outcome: Equatable, Sendable {
        case done
        /// The owner declined the prompt: the command to run in a terminal instead.
        case showCommand(String)
        /// Something else is at the link's path, and is left alone.
        case occupied
        /// The change failed, for this reason.
        case failed(String)
    }

    public let links: CommandLineLinks
    /// The bundled Claude Desktop extension, when this build carries one.
    public let extensionFile: URL?
    private let administrator: any AdministratorRunning
    private let open: @MainActor (URL) -> Void

    public init(
        links: CommandLineLinks, administrator: any AdministratorRunning = OsascriptAdministrator(),
        extensionFile: URL?, open: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.links = links
        self.administrator = administrator
        self.extensionFile = extensionFile
        self.open = open
    }

    /// The links of the app at `bundle`: its helper, and the link at `/usr/local/bin`; a development
    /// build takes the link from `OUTWRIGHT_COMMAND_LINK`, so the setting can be tried without
    /// administrator rights.
    public nonisolated static func links(
        bundle: URL, environment: [String: String], overrides: Bool
    ) -> CommandLineLinks {
        let helper = bundle.appending(path: "Contents/Helpers/outwright")
        var link = URL(fileURLWithPath: "/usr/local/bin/outwright")
        if overrides, let other = environment["OUTWRIGHT_COMMAND_LINK"], other.hasPrefix("/") {
            link = URL(fileURLWithPath: other)
        }
        // Homebrew's own link (a cask or `make mac`), where it is not the link itself.
        let homebrew = URL(fileURLWithPath: "/opt/homebrew/bin/outwright")
        return CommandLineLinks(helper: helper, link: link, also: homebrew == link ? [] : [homebrew])
    }

    /// The Claude Desktop extension among `resources`, when it is there.
    public nonisolated static func extensionFile(in resources: URL?) -> URL? {
        guard let file = resources?.appending(path: "Outwright.mcpb") else { return nil }
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// This app's.
    public static func bundled() -> CommandLineAccess {
        CommandLineAccess(
            links: links(
                bundle: Bundle.main.bundleURL, environment: ProcessInfo.processInfo.environment,
                overrides: MacEngine.overrides),
            extensionFile: extensionFile(in: Bundle.main.resourceURL))
    }

    public func switchOn() async -> Outcome { await run { () throws(CommandLineError) in try links.switchOn() } }

    public func switchOff() async -> Outcome { await run { () throws(CommandLineError) in try links.switchOff() } }

    private func run(_ change: () throws(CommandLineError) -> Void) async -> Outcome {
        do {
            try change()
            return .done
        } catch {
            switch error {
            case .notOurs: return .occupied
            case .failed(let reason): return .failed(reason)
            case .notPermitted(let command):
                switch await administrator.run(command) {
                case .done: return .done
                case .declined: return .showCommand(error.terminalCommand ?? command)
                case .failed(let reason): return .failed(reason)
                }
            }
        }
    }

    /// Opens the bundled extension: Claude Desktop installs it.
    public func addToClaudeDesktop() {
        guard let extensionFile else { return }
        open(extensionFile)
    }
}
