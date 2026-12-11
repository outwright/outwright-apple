// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// How this Mac app was installed, which decides how it is updated and uninstalled: Homebrew's
/// cask, the downloaded installer, or a build of one's own.
public enum MacInstallation: Equatable, Sendable {
    /// Homebrew's cask, with the brew that installed it.
    case homebrew(brew: URL)
    /// The signed installer from the release (its receipt `app.outwright.outwright.pkg`).
    case installer
    /// Anything else: a build of one's own, wherever it is.
    case ownBuild

    /// The installer's receipt.
    public static let receipt = "app.outwright.outwright.pkg"
    /// Where the cask and the installer put the app.
    public static let applicationsPath = "/Applications/Outwright.app"
    /// Homebrew's prefixes: Apple silicon's, then Intel's.
    static let brewPrefixes = ["/opt/homebrew", "/usr/local"]

    /// How the app at appPath, of version, was installed. A version that is not a plain release, an
    /// app elsewhere than /Applications, or a cask or receipt at another version (a leftover) is an
    /// own build, so nothing is ever upgraded or removed through a way it was not installed.
    public static func detect(appPath: String, version: String, probe: MacInstallationProbe) async -> MacInstallation {
        guard MacVersion.isRelease(version), appPath == applicationsPath else { return .ownBuild }
        for prefix in brewPrefixes
        where probe.fileExists("\(prefix)/Caskroom/outwright/\(version)") && probe.fileExists("\(prefix)/bin/brew") {
            return .homebrew(brew: URL(fileURLWithPath: "\(prefix)/bin/brew"))
        }
        if await probe.receiptVersion() == version { return .installer }
        return .ownBuild
    }
}

/// What detecting the installation looks at: files, and the installer's receipt.
public struct MacInstallationProbe: Sendable {
    public var fileExists: @Sendable (String) -> Bool
    /// The installer receipt's version, nil without one.
    public var receiptVersion: @Sendable () async -> String?

    public init(
        fileExists: @escaping @Sendable (String) -> Bool, receiptVersion: @escaping @Sendable () async -> String?
    ) {
        self.fileExists = fileExists
        self.receiptVersion = receiptVersion
    }

    /// This Mac: its files, and `pkgutil --pkg-info`'s version line.
    public static let live = MacInstallationProbe(
        fileExists: { FileManager.default.fileExists(atPath: $0) },
        receiptVersion: {
            let output = await MacProcess.run("/usr/sbin/pkgutil", ["--pkg-info", MacInstallation.receipt])
            return output.flatMap { MacInstallationProbe.version(inPkgInfo: $0) }
        })

    /// The `version:` line of `pkgutil --pkg-info`.
    static func version(inPkgInfo text: String) -> String? {
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "version" {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}

/// A program run to its end, off the main actor: its standard output when it exits 0, capped.
enum MacProcess {
    static let maxOutput = 1 << 20

    static func run(_ path: String, _ arguments: [String]) async -> String? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            // Read to the end, keeping at most maxOutput, so a program that writes more never
            // blocks on a full pipe.
            var data = Data()
            while true {
                let chunk = out.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                if data.count < maxOutput { data.append(chunk.prefix(maxOutput - data.count)) }
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(bytes: data, encoding: .utf8)
        }.value
    }
}
