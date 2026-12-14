// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightUI

/// What updating and uninstalling ask of the Mac, so each step can be tested apart from it.
public protocol MacSystem: Sendable {
    /// The file at url, downloaded to a temporary folder.
    func download(_ url: URL) async throws(MacUpdateError) -> URL
    /// The team id of the Developer ID Installer certificate that signed the package; nil when it
    /// is unsigned or its signature does not check.
    func installerTeam(of pkg: URL) async -> String?
    /// Stops the daemon as the cask does: once its outbox is sent, at most two minutes, then at once.
    func stopDaemon() async
    /// Keeps what is open in the app (a message being written, a change waiting) while the daemon
    /// runs; false when some of it could not be kept, its window saying why.
    func keepOpenWork() async -> Bool
    /// Keeps the daemon from being started again (the app starts one on demand) until `release`,
    /// and keeps what stops it at hand for when the app is gone.
    func hold() async
    /// Lets the daemon be started again, and the app reach it, after a step was cancelled.
    func release() async
    /// Opens Terminal running the command, where the owner types their password for sudo.
    func openInTerminal(_ command: String) async throws(MacUpdateError)
    func open(_ url: URL) async
    /// Quits this app, whatever is open (kept before the daemon stopped), and opens the one at app
    /// once it has gone.
    func relaunch(_ app: URL) async
    /// Removes every secret the daemon keeps (accounts.forget), the owner having said yes.
    func forget() async throws(MacUpdateError)
    func moveToBin(_ url: URL) async throws(MacUpdateError)
    /// Removes the files and folders, those already gone ignored; throws why one could not be removed.
    func remove(_ paths: [String]) async throws(MacUpdateError)
    /// Removes the files once this app has quit, which would write them again on its way out.
    func removeAfterQuit(_ paths: [String]) async
    /// Removes a download and the folder it was put in.
    func discard(_ download: URL) async
}

/// A step of an update or uninstall that failed, with what to tell the owner.
public enum MacUpdateError: Error, Equatable, Sendable {
    case failed(String)
}

/// How an update ended.
public enum MacUpdateOutcome: Equatable, Sendable {
    /// Homebrew does it, in the Terminal window opened.
    case handedToTerminal
    case installed
    /// A build that cannot be updated here: the release's page opened.
    case openedReleasePage
    /// The download was not the release's installer; nothing was changed.
    case refused(String)
    /// The owner cancelled the system's prompt; nothing was changed.
    case cancelled
    case failed(String)
}

/// Updates the app the way it was installed: Homebrew in Terminal, the release's installer here
/// with the system's prompt, or for a build of one's own the release's page.
@MainActor
public final class MacUpdater {
    let system: any MacSystem
    let administrator: any AdministratorRunning
    /// The team whose Developer ID Installer signs the release; nil in a build that installs none.
    let installerTeam: String?
    /// The programs the install runs as root, and where it puts its copy.
    let tools: InstallTools

    public init(
        system: any MacSystem, administrator: any AdministratorRunning, installerTeam: String?,
        tools: InstallTools = InstallTools()
    ) {
        self.system = system
        self.administrator = administrator
        self.installerTeam = installerTeam
        self.tools = tools
    }

    public func update(to release: MacRelease, installation: MacInstallation) async -> MacUpdateOutcome {
        switch installation {
        case .homebrew(let brew):
            do throws(MacUpdateError) {
                try await system.openInTerminal("\(CommandLineLinks.shellQuoted(brew.path)) upgrade -y outwright")
                return .handedToTerminal
            } catch {
                return .failed(error.reason)
            }
        case .installer:
            guard let team = installerTeam, let installer = release.installer else { return await openPage(release) }
            return await install(installer, team: team)
        case .ownBuild:
            return await openPage(release)
        }
    }

    private func openPage(_ release: MacRelease) async -> MacUpdateOutcome {
        await system.open(release.page)
        return .openedReleasePage
    }

    /// Downloads the installer, checks it is the team's, keeps what is open in the app while the
    /// daemon runs (nothing more is done when it cannot be: the owner sees why and may update
    /// again), holds and stops the daemon and installs it with the system's prompt; the daemon is
    /// released again when the owner cancels.
    private func install(_ installer: URL, team: String) async -> MacUpdateOutcome {
        let pkg: URL
        do throws(MacUpdateError) { pkg = try await system.download(installer) } catch { return .failed(error.reason) }
        guard await system.installerTeam(of: pkg) == team else {
            await system.discard(pkg)
            return .refused(String(localized: "The download is not Outwright's signed installer.", bundle: .module))
        }
        guard await system.keepOpenWork() else {
            await system.discard(pkg)
            return .cancelled
        }
        await system.hold()
        await system.stopDaemon()
        let command = Self.installCommand(pkg: pkg, team: team, tools: tools)
        let result = await administrator.run(command)
        await system.discard(pkg)
        switch result {
        case .done:
            await system.relaunch(URL(fileURLWithPath: MacInstallation.applicationsPath))
            return .installed
        case .declined:
            await system.release()
            return .cancelled
        case .failed(let reason):
            await system.release()
            return .failed(reason)
        }
    }

    /// What root runs to install `pkg`: it copies the package into a folder of its own that only
    /// root may write, checks the copy is signed by `team` through Apple's chain (as
    /// `team(inSignature:)` reads it) and installs the copy. The download the app checked sits where
    /// the owner's processes may write, so the file installed is never that one.
    nonisolated static func installCommand(pkg: URL, team: String, tools: InstallTools) -> String {
        let quoted = CommandLineLinks.shellQuoted
        // The team id is letters and digits (checked when read); anything else matches nothing.
        let safeTeam = team.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? team : "-"
        /// The signature has the line, whitespace around it aside.
        func line(_ pattern: String) -> String {
            "printf '%s\\n' \"$s\" | /usr/bin/grep -qx '[[:space:]]*\(pattern)[[:space:]]*' || exit 1"
        }
        let lines = [
            "d=$(/usr/bin/mktemp -d \(quoted(tools.scratch + "/outwright-install.XXXXXX"))) || exit 1",
            "trap '/bin/rm -rf \"$d\"' EXIT",
            "/bin/cp \(quoted(pkg.path)) \"$d/Outwright.pkg\" || exit 1",
            "s=$(\(quoted(tools.pkgutil)) --check-signature \"$d/Outwright.pkg\") || exit 1",
            line(#"Status: signed by a developer certificate issued by Apple for distribution"#),
            line(#"2\. Developer ID Certification Authority"#),
            line(#"3\. Apple Root CA"#),
            "printf '%s\\n' \"$s\" | /usr/bin/grep -m 1 '^[[:space:]]*1\\. Developer ID Installer:'"
                + " | /usr/bin/grep -q '(\(safeTeam))[[:space:]]*$' || exit 1",
            "\(quoted(tools.installer)) -pkg \"$d/Outwright.pkg\" -target /"
        ]
        return lines.joined(separator: "\n")
    }

    /// The team id in `pkgutil --check-signature`'s first Developer ID Installer line, the last
    /// parenthesis of `Developer ID Installer: Name (TEAMID)`.
    nonisolated static func team(inSignature text: String) -> String? {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        // Apple's own chain only: a certificate anyone can make may carry the same name.
        guard lines.contains("Status: signed by a developer certificate issued by Apple for distribution"),
            lines.contains("2. Developer ID Certification Authority"), lines.contains("3. Apple Root CA"),
            let line = lines.first(where: { $0.hasPrefix("1. Developer ID Installer:") }),
            let open = line.lastIndex(of: "("), let close = line.lastIndex(of: ")"), open < close,
            line.index(after: close) == line.endIndex
        else { return nil }
        let team = line[line.index(after: open)..<close]
        guard (1...20).contains(team.count), team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return nil
        }
        return String(team)
    }
}

/// What the install runs as root: the system's own programs, and the folder its copy is made in.
public struct InstallTools: Sendable {
    var pkgutil = "/usr/sbin/pkgutil"
    var installer = "/usr/sbin/installer"
    var scratch = "/private/var/tmp"

    public init() {}

    init(pkgutil: String, installer: String, scratch: String) {
        self.pkgutil = pkgutil
        self.installer = installer
        self.scratch = scratch
    }
}

extension MacUpdateError {
    var reason: String {
        switch self {
        case .failed(let reason): reason
        }
    }
}
