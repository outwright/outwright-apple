// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

extension AppModel {
    /// The attention item of an account whose automatic replies go out now.
    static let autoRepliesOn = "autoreplies.on"
    /// The attention item of an account whose replies another app set on its server.
    static let autoRepliesElsewhere = "autoreplies.elsewhere"

    /// Whether the item's banner turns the replies off: only Outwright's own, never another app's.
    static func turnsOff(_ item: AttentionItem) -> Bool { item.id == autoRepliesOn }

    /// The banners of accounts whose automatic replies go out now, Outwright's or another app's.
    func autoRepliesItems(_ accounts: [EngineAccount]) -> [AttentionItem] {
        accounts.compactMap { account in
            let ids = Set(account.attention?.map(\.id) ?? [])
            if ids.contains(Self.autoRepliesOn) {
                return AttentionItem(
                    id: Self.autoRepliesOn, account: account.id, text: L10n.string("Automatic replies are on"),
                    action: .accountSettings)
            }
            guard ids.contains(Self.autoRepliesElsewhere) else { return nil }
            return AttentionItem(
                id: Self.autoRepliesElsewhere, account: account.id,
                text: L10n.string("Automatic replies are on (set by another app)"), action: .accountSettings)
        }
    }

    /// Turns the account's automatic replies off, keeping their message and period for next time.
    func turnOffAutoReplies(account: String) async {
        guard
            let held = await onEngine({ client throws(ClientError) in try await client.autoReplies(account: account) }),
            held.enabled, !held.setElsewhere
        else { return }
        var setting = held.setting
        setting.enabled = false
        let off = setting
        _ = await onEngine { client throws(ClientError) in try await client.setAutoReplies(account: account, off) }
        await updateAttention()
    }
}
