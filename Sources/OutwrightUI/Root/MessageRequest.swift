// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// What a tapped new-mail notice opens: its message, or for the summary of many, its account's
/// Inbox, by the engine's ids. On the Mac a message opened in a window of its own is one too, the
/// window opened by the request's `id`.
public struct MessageRequest: Sendable, Equatable, Identifiable {
    /// Which request this is (a window's), apart from what it opens.
    public let id: UUID
    public let message: String?
    public let account: String?

    public init(id: UUID = UUID(), message: String?, account: String?) {
        self.id = id
        self.message = message
        self.account = account
    }

    /// From a tapped notice's `userInfo`: the message's engine id (`m42`) and the account's id. Nil
    /// when it names neither. A notice posted before the upgrade onto the engine names its message
    /// by the Swift store's number, which names another message on the engine, or none: it opens
    /// its account's Inbox (the account's id in the engine's lower case), never a message.
    public init?(userInfo: [AnyHashable: Any]) {
        let message = (userInfo["message"] as? String).flatMap(Self.messageID)
        let fromBefore = userInfo["message"] is Int64 || userInfo["message"] is Int
        var account = (userInfo["account"] as? String).flatMap { $0.isEmpty || $0.count > 200 ? nil : $0 }
        if fromBefore, let old = account.flatMap(UUID.init(uuidString:)) {
            account = old.uuidString.lowercased()
        }
        guard message != nil || account != nil else { return nil }
        self.init(message: message, account: account)
    }

    /// A message's engine id, `m` and a number; nil for text that is none.
    private static func messageID(_ text: String) -> String? {
        guard text.first == "m", let number = Int64(text.dropFirst()), number > 0 else { return nil }
        return text
    }
}
