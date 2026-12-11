// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightClient

/// A message handed to the outbox, for the "Sending…" toast.
public struct SendingMail: Equatable, Sendable {
    public let id = UUID()
    /// The engine's id of the account it is sent from.
    public let account: String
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
    func startCompose(_ request: ComposeRequest, locale: Locale) async -> ComposeModel? {
        let model = await ComposeModel.start(
            request: request, client: client, accounts: composeAccounts, accountInView: engineAccountInView?.id,
            defaultAccount: composeDefaultAccount, locale: locale, protectionScreens: modules.protectionScreens,
            protectionAccount: { [weak self] id in self?.engineAccounts.first { $0.id == id } })
        if let model { composeOpened(model) }
        return model
    }

    /// The compose sheet sent a message from `account`: the toast shows while the account's mail is
    /// brought in step, which sends it.
    func sent(from account: String) async {
        usage.signal(.mailSent)
        let current = SendingMail(account: account)
        sending = current
        _ = try? await client.refresh(area: .mail, account: account)
        // Sent once the refresh is done: the toast goes then.
        if sending == current { sending = nil }
        // A refusal shows its banner now, not at the next look.
        await updateAttention()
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
