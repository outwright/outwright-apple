// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightClient

/// A message handed to the outbox, for the "Sending…" toast.
public struct SendingMail: Equatable, Sendable {
    public let id = UUID()
    /// The engine's id of the account it is sent from.
    public let account: String
    /// The send the engine holds for Undo while the hold lasts; nil once it is over, or when none was asked.
    public internal(set) var held: HeldSend?

    /// The toast offers Undo.
    public var canUndo: Bool { held != nil }
}

/// A send the engine holds before it goes (Undo send): its change, its draft, its account and how long.
public struct HeldSend: Equatable, Sendable {
    public let pending: String
    public let draft: String
    public let account: String
    public let hold: Duration
}

/// Settings › Undo send: on by default, waiting 10 seconds.
public enum UndoSend {
    /// The waits offered, in seconds.
    public static let delays = [5, 10, 20, 30]
    public static let defaultDelay = 10

    /// The seconds a send waits as Settings has it; 0 when Undo send is off.
    public static func hold(_ defaults: UserDefaults) -> Int {
        guard defaults.object(forKey: SettingsKeys.undoSend) as? Bool ?? true else { return 0 }
        let delay = defaults.integer(forKey: SettingsKeys.undoSendDelay)
        return delays.contains(delay) ? delay : defaultDelay
    }
}

/// Writing a message on the engine, and after Send a toast while it goes. A refusal is the
/// account's attention, on every tab.
extension AppModel {
    /// The accounts a message can be written from, as the engine has them: all but the ones whose
    /// provider this build lacks.
    var composeAccounts: [ComposeAccount] {
        engineAccounts.compactMap { account in
            if setup.isUnavailable(account) { return nil }
            return ComposeAccount(
                id: account.id, name: account.senderName, email: account.address, colorIndex: account.color,
                accountName: account.name, initials: account.badgeInitials, senders: account.senders)
        }
    }

    /// The engine's id of the account new mail is from when none is in view (Settings › Default account).
    var composeDefaultAccount: String? {
        defaultAccountID
    }

    /// Starts the message the request asks for, as the engine has it; nil when it can't be had.
    func startCompose(
        _ request: ComposeRequest, locale: Locale, defaults: UserDefaults = .standard
    ) async -> ComposeModel? {
        let model = await ComposeModel.start(
            request: request, client: client, accounts: composeAccounts, accountInView: engineAccountInView?.id,
            defaultAccount: composeDefaultAccount, locale: locale, protectionScreens: modules.protectionScreens,
            protectionAccount: { [weak self] id in self?.engineAccounts.first { $0.id == id } })
        if let model {
            model.sendHold = UndoSend.hold(defaults)
            composeOpened(model)
        }
        return model
    }

    /// The compose sheet sent a message from `account`: the toast shows while the account's mail is
    /// brought in step, which sends it. A send `held` for Undo waits out its hold first, the toast
    /// offering Undo meanwhile; undone, or another send's toast in its place, nothing more is done here.
    func sent(from account: String, held: HeldSend? = nil) async {
        usage.signal(.mailSent)
        var current = SendingMail(account: account, held: held)
        sending = current
        if let held {
            await sendHoldWait(held.hold)
            // Undone, released on the way to the background, or another send's toast in its place.
            guard let now = sending, now.id == current.id, now.held != nil else { return }
            current.held = nil
            sending = current
        }
        _ = try? await client.refresh(area: .mail, account: account)
        // Sent once the refresh is done: the toast goes then.
        if sending?.id == current.id { sending = nil }
        // A refusal shows its banner now, not at the next look.
        await updateAttention()
    }

    /// Undo in the sending toast: the held send is taken out of the engine's queue and its message
    /// opens again in compose. Too late (it left meanwhile), the toast goes and nothing opens; not
    /// done for another reason (the engine did not answer), the toast and its Undo come back.
    func undoSend() async {
        guard let toast = sending, let held = toast.held else { return }
        sending = nil
        do throws(ClientError) {
            try await client.discardPending(held.pending)
        } catch {
            if case .engine(let code, _, _) = error, code == "not_found" { return }
            if sending == nil { sending = toast }
            return
        }
        compose(.draft(held.draft))
    }

    /// The app is going where it may be suspended: every send the engine holds goes now (the engine
    /// sends them before it answers), the ones a relaunch in the background knows nothing of too.
    func releaseHeldSends() async {
        let toast = sending?.held == nil ? nil : sending?.id
        _ = try? await client.releaseHeld()
        // Sent: its toast goes, and the hold's end does nothing more.
        if let toast, sending?.id == toast { sending = nil }
    }
}

extension AppModel {
    /// A message opened in compose: kept on every trip to the background while it is open.
    func composeOpened(_ model: ComposeModel) {
        openCompose.removeAll { $0.model == nil || $0.model === model }
        openCompose.append(WeakCompose(model: model))
    }
}

/// A message open in compose, held weakly.
struct WeakCompose {
    weak var model: ComposeModel?
}
