// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import AppKit
public import OutwrightClient

/// Asking the owner to let Outwright notify, on the Mac: the daemon shows new mail and reminders
/// under its own bundle, and macOS shows the permission prompt only to a process LaunchServices
/// started, which the daemon (started by the app) is not. So while its notices are not allowed, the
/// app opens the daemon's bundle once with the ask argument: that process asks and quits, and the
/// daemon reads the answer.
public struct MacNotificationAsk: Sendable {
    /// Whether the daemon's notices are allowed now.
    var allowed: @Sendable () async -> Bool
    /// Shows the prompt; false when it could not be shown.
    var prompt: @Sendable () async -> Bool
    /// Hands the reminders over again, now that they can be shown.
    var replan: @Sendable () async -> Void

    init(
        allowed: @escaping @Sendable () async -> Bool, prompt: @escaping @Sendable () async -> Bool,
        replan: @escaping @Sendable () async -> Void
    ) {
        self.allowed = allowed
        self.prompt = prompt
        self.replan = replan
    }

    /// Whether the owner allows the daemon's notices, asked first when not yet.
    public func ask() async -> Bool {
        if await allowed() { return true }
        guard await prompt() else { return false }
        guard await allowed() else { return false }
        await replan()
        return true
    }

    /// The daemon's argument that only asks (`darwin.AskNotifications`).
    static let askArgument = "--ask-notifications"
    /// How long the owner is given to answer the prompt.
    static let answerWait: Duration = .seconds(600)

    /// This app's: the daemon reached through `client`, its bundle in this app's `Contents/Helpers`.
    public static func daemon(client: EngineClient, bundle: URL = Bundle.main.bundleURL) -> MacNotificationAsk {
        let daemonBundle = bundle.appending(path: "Contents/Helpers/Outwright Daemon.app", directoryHint: .isDirectory)
        return MacNotificationAsk(
            allowed: { (try? await client.notificationsAllowed()) ?? false },
            prompt: { await openToAsk(daemonBundle) },
            replan: { try? await client.remindersAgain() })
    }

    /// Opens the daemon's bundle through LaunchServices, a new instance beside the running daemon,
    /// with the ask argument, and waits for it to quit (the owner answered), at most `answerWait`.
    @MainActor
    static func openToAsk(_ daemonBundle: URL) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = [askArgument]
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        configuration.addsToRecentItems = false
        guard let asking = try? await NSWorkspace.shared.openApplication(at: daemonBundle, configuration: configuration)
        else { return false }
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: answerWait)
        while !asking.isTerminated, clock.now < end {
            try? await Task.sleep(for: .milliseconds(250))
        }
        return true
    }
}
