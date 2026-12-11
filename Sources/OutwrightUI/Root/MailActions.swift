// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightClient

/// What the mail commands act on: one conversation (open, or chosen in the list) or several rows
/// chosen together, and which folders are Drafts.
public struct MailSelection: Equatable, Sendable {
    /// The conversation's messages, or the chosen rows.
    public var messages: [MailRow]
    /// The messages are one conversation, answered as one.
    public var isOneConversation: Bool
    /// The Drafts folders' ids: a draft is written on, never answered.
    public var draftFolders: Set<String>
    /// The Junk folders' ids: mail there is reported not junk, never junk.
    public var junkFolders: Set<String>

    /// Nothing chosen.
    public static let none = MailSelection(rows: [])

    /// One conversation, its messages as known (the list's row at least).
    public init(conversation: [MailRow], draftFolders: Set<String> = [], junkFolders: Set<String> = []) {
        messages = conversation
        isOneConversation = true
        self.draftFolders = draftFolders
        self.junkFolders = junkFolders
    }

    /// Rows chosen together; one row is a conversation of its own.
    public init(rows: [MailRow], draftFolders: Set<String> = [], junkFolders: Set<String> = []) {
        messages = rows
        isOneConversation = rows.count == 1
        self.draftFolders = draftFolders
        self.junkFolders = junkFolders
    }
}

/// Which mail commands a selection enables, and the message Reply, Reply All and Forward answer:
/// the newest of a conversation that is not a draft. New Message is always there.
public struct MailActions: Equatable, Sendable {
    /// The message answered or forwarded; nil when none can be.
    public let replyTarget: String?
    public let canDelete: Bool
    public let canArchive: Bool
    /// Some message is unread.
    public let canMarkRead: Bool
    /// Every message is read.
    public let canMarkUnread: Bool
    /// Something is chosen to flag, or to unflag when `isFlagged`.
    public let canFlag: Bool
    /// Every message is flagged: Flag takes the flag away.
    public let isFlagged: Bool
    /// The messages are of one account, whose folders they can move to.
    public let canMove: Bool
    /// Report junk (Junk or Phishing): something chosen that is not all in Junk.
    public let canReport: Bool
    /// Not junk: everything chosen is in Junk.
    public let canNotJunk: Bool

    public var canReply: Bool { replyTarget != nil }
    public var canReplyAll: Bool { replyTarget != nil }
    public var canForward: Bool { replyTarget != nil }

    public init(selection: MailSelection) {
        let messages = selection.messages
        if selection.isOneConversation {
            replyTarget = messages
                .filter { !selection.draftFolders.contains($0.folder) }
                .max { $0.date < $1.date }?.id
        } else {
            replyTarget = nil
        }
        canDelete = !messages.isEmpty
        canArchive = !messages.isEmpty
        canMarkRead = messages.contains(where: \.unread)
        canMarkUnread = !messages.isEmpty && !canMarkRead
        canFlag = !messages.isEmpty
        isFlagged = !messages.isEmpty && messages.allSatisfy(\.flagged)
        canMove = Set(messages.map(\.account)).count == 1
        let inJunk = !messages.isEmpty && messages.allSatisfy { selection.junkFolders.contains($0.folder) }
        canReport = !messages.isEmpty && !inJunk
        canNotJunk = inJunk
    }
}
