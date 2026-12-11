// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// One new message to notify about, as `mail.new_notices` and `push.received` answer it: its
/// account and message ids, the sender (someone else's text), the subject (empty for a protected
/// message not opened), whether it is protected, and whether it is the Inbox's Focused.
public struct MailNotice: Sendable, Equatable, Decodable {
    public var account: String
    public var message: String
    public var from: MailAddress
    public var subject: String
    public var isProtected: Bool
    public var isFocused: Bool

    public init(
        account: String, message: String, from: MailAddress, subject: String, isProtected: Bool, isFocused: Bool
    ) {
        self.account = account
        self.message = message
        self.from = from
        self.subject = subject
        self.isProtected = isProtected
        self.isFocused = isFocused
    }

    enum CodingKeys: String, CodingKey {
        case account, message, from, subject, isProtected = "protected", isFocused = "focused"
    }

    public init(from decoder: any Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        account = try row.decode(String.self, forKey: .account)
        message = try row.decode(String.self, forKey: .message)
        from = try row.decodeIfPresent(MailAddress.self, forKey: .from) ?? MailAddress(email: "")
        subject = try row.decodeIfPresent(String.self, forKey: .subject) ?? ""
        isProtected = try row.decodeIfPresent(Bool.self, forKey: .isProtected) ?? false
        isFocused = try row.decodeIfPresent(Bool.self, forKey: .isFocused) ?? true
    }
}

/// One local new-mail notification: a message, or the summary of those past the limit.
public struct PlannedNotice: Sendable, Equatable {
    public var identifier: String
    public var title: String
    public var body: String
    public var account: String
    /// Nil for the summary.
    public var message: String?

    public init(identifier: String, title: String, body: String, account: String, message: String?) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.account = account
        self.message = message
    }
}

/// The words a push's notification shows in place of its generic text.
public struct PushNoticeText: Sendable, Equatable {
    public var title: String
    public var body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

/// The notices for new mail: the local ones for one account (the newest `limit` each its own, the
/// rest as one), and the words of a push's notification.
public enum NoticePlan {
    public static let limit = 10
    /// What a protected message shows in a notice when the caller gives no words of its own.
    public static let encryptedBody = "Encrypted message"
    public static let identifierPrefix = "outwright.mail."

    /// `notices` oldest first, as the engine answers them; `more` words "N more" for the summary.
    /// The sender's name, else its address, else `accountName` is the title; the subject is the
    /// body. In posting order: iOS stacks the last posted on top, so the summary comes first and
    /// the newest message last. A protected message's body is `protectedBody` (its subject is never
    /// put on a lock screen).
    public static func plan(
        _ notices: [MailNotice], accountName: String, protectedBody: String = encryptedBody,
        more: (Int) -> String
    ) -> [PlannedNotice] {
        guard let newest = notices.last else { return [] }
        let prefix = identifierPrefix + newest.account + "."
        var planned: [PlannedNotice] = []
        if notices.count > limit {
            planned.append(
                PlannedNotice(
                    identifier: prefix + "more." + newest.message, title: more(notices.count - limit), body: "",
                    account: newest.account, message: nil))
        }
        planned += notices.suffix(limit).map { notice in
            PlannedNotice(
                identifier: prefix + notice.message, title: sender(notice, accountName),
                body: notice.isProtected ? protectedBody : notice.subject, account: notice.account,
                message: notice.message)
        }
        return planned
    }

    /// The words for the notices a push brought, oldest first; nil for none. The newest speaks
    /// for several. A protected message's subject is never shown: `protectedBody` is.
    public static func pushText(
        _ notices: [MailNotice], accountName: String, protectedBody: String = encryptedBody,
        many: (Int) -> String
    ) -> PushNoticeText? {
        guard let newest = notices.last else { return nil }
        let from = sender(newest, accountName)
        let subject = newest.isProtected ? protectedBody : newest.subject
        if notices.count == 1 {
            return PushNoticeText(title: from, body: subject)
        }
        return PushNoticeText(title: many(notices.count), body: "\(from): \(subject)")
    }

    /// What a new-mail notification carries for its tap: the account, and the message when it
    /// names one (`MessageRequest(userInfo:)` reads it).
    public static func userInfo(account: String, message: String?) -> [String: String] {
        var info = ["account": account]
        if let message { info["message"] = message }
        return info
    }

    /// Whether a tapped notification is about new mail: a local notice, or a push's (which carries
    /// its subscription id, `s`).
    public static func isNewMail(identifier: String, userInfo: [AnyHashable: Any]) -> Bool {
        identifier.hasPrefix(identifierPrefix) || userInfo["s"] is String
    }

    static func sender(_ notice: MailNotice, _ accountName: String) -> String {
        let name = (notice.from.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let email = notice.from.email.trimmingCharacters(in: .whitespacesAndNewlines)
        return email.isEmpty ? accountName : email
    }
}
