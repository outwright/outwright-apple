// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightUI

/// How an uninstall ended.
public enum MacUninstallOutcome: Equatable, Sendable {
    /// Homebrew does it, in the Terminal window opened.
    case handedToTerminal
    case removed
    /// The app and its data are gone, but the passwords could not be removed; why.
    case removedKeepingPasswords(String)
    /// The app is gone, but some of its data could not be removed; why.
    case removedKeepingData(String)
    /// The owner cancelled the system's prompt; nothing was changed.
    case cancelled
    case failed(String)
}

/// Uninstalls the app the way it was installed: Homebrew in Terminal (`--zap` with the data, whose
/// zap removes the passwords too), the release's installer with the system's prompt, or a build of
/// one's own to the Bin. The app goes first, so a prompt the owner cancels loses nothing; then, with
/// the data, the passwords (the daemon, held running, removes them), the daemon stopped, and the
/// data. After anything but `.cancelled` and `.failed` the caller quits the app; what could not be
/// removed is said first.
@MainActor
public final class MacUninstaller {
    let system: any MacSystem
    let administrator: any AdministratorRunning
    /// The daemon's home: the accounts and the mail.
    let home: URL
    /// Removes the command line's link when it is ours; the command to run with administrator rights
    /// when the owner's own rights are not enough, nil when it is done or not ours; throws why it could
    /// not be removed.
    let unlink: @MainActor () throws(MacUpdateError) -> String?

    public init(
        system: any MacSystem, administrator: any AdministratorRunning, home: URL,
        unlink: @escaping @MainActor () throws(MacUpdateError) -> String?
    ) {
        self.system = system
        self.administrator = administrator
        self.home = home
        self.unlink = unlink
    }

    /// What goes with the data: the daemon's home and the app's own folder now, its preferences and
    /// saved window state once the app has quit (it writes them on its way out).
    nonisolated static func dataPaths(home: URL) -> (now: [String], afterQuit: [String]) {
        let library = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library").path
        let support = home.deletingLastPathComponent().path
        return (
            [home.path, "\(support)/app.outwright.outwright"],
            [
                "\(library)/Preferences/app.outwright.outwright.plist",
                "\(library)/Saved Application State/app.outwright.outwright.savedState"
            ]
        )
    }

    public func uninstall(installation: MacInstallation, removingData: Bool, app: URL) async -> MacUninstallOutcome {
        switch installation {
        case .homebrew(let brew):
            // Homebrew removes its own link to the command line, and the app's data with --zap.
            let zap = removingData ? " --zap" : ""
            do throws(MacUpdateError) {
                let brewPath = CommandLineLinks.shellQuoted(brew.path)
                try await system.openInTerminal("\(brewPath) uninstall\(zap) outwright")
                return .handedToTerminal
            } catch {
                return .failed(error.reason)
            }
        case .installer:
            let forgetReceipt = "/usr/sbin/pkgutil --forget \(MacInstallation.receipt)"
            let remove = "rm -rf \(CommandLineLinks.shellQuoted(app.path)) && \(forgetReceipt)"
            return await removeApp(removingData: removingData) { link in
                await self.asAdministrator([remove, link].compactMap { $0 }.joined(separator: " && "))
            }
        case .ownBuild:
            return await removeApp(removingData: removingData) { link in
                // The link first: a prompt cancelled there leaves the app where it was.
                if let link, let refused = await self.asAdministrator(link) { return refused }
                do throws(MacUpdateError) {
                    try await self.system.moveToBin(app)
                } catch {
                    return .failed(error.reason)
                }
                return nil
            }
        }
    }

    /// The daemon held, the app removed by `remove` (given the link's command, when it needs rights),
    /// then with the data the passwords, the daemon stopped and the data removed. A removal that did
    /// not happen releases the daemon and loses nothing.
    private func removeApp(
        removingData: Bool, remove: (_ link: String?) async -> MacUninstallOutcome?
    ) async -> MacUninstallOutcome {
        await system.hold()
        let link: String?
        do throws(MacUpdateError) {
            link = try unlink()
        } catch {
            // A link that could not go stops the uninstall before anything is removed.
            await system.release()
            return .failed(error.reason)
        }
        if let stopped = await remove(link) {
            await system.release()
            return stopped
        }
        var kept: MacUninstallOutcome?
        if removingData {
            do throws(MacUpdateError) {
                try await system.forget()
            } catch {
                kept = .removedKeepingPasswords(error.reason)
            }
        }
        await system.stopDaemon()
        if removingData {
            let paths = Self.dataPaths(home: home)
            do throws(MacUpdateError) {
                try await system.remove(paths.now)
            } catch {
                kept = kept ?? .removedKeepingData(error.reason)
            }
            await system.removeAfterQuit(paths.afterQuit)
        }
        return kept ?? .removed
    }

    /// Runs command with the system's prompt: nil when done, else how the uninstall ends.
    private func asAdministrator(_ command: String) async -> MacUninstallOutcome? {
        switch await administrator.run(command) {
        case .done: nil
        case .declined: .cancelled
        case .failed(let reason): .failed(reason)
        }
    }
}
