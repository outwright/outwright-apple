// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
public import SwiftUI

/// A command of the menu bar's Message menu.
public enum MailCommand: Sendable {
    case reply, replyAll, forward, delete, archive, markRead, markUnread
    /// Flag, or take the flag away when every message has one.
    case flag
    /// Move to another folder of the messages' account (a folder picker).
    case move
    /// Report junk's Junk and Phishing, and Not junk in Junk.
    case reportJunk, reportPhishing, notJunk
    /// Block the sender: their mail goes to Junk from now on.
    case blockSender

    /// What Report junk's Junk and Phishing, and Not junk, report; nil for the other commands.
    var report: MailReport? {
        switch self {
        case .reportJunk: .junk
        case .reportPhishing: .phishing
        case .notJunk: .notJunk
        default: nil
        }
    }

    /// What Reply, Reply All and Forward write to `target`; nil for the other commands.
    func answer(to target: String) -> ComposeRequest.Kind? {
        switch self {
        case .reply: .reply(target)
        case .replyAll: .replyAll(target)
        case .forward: .forward(target)
        case .delete, .archive, .markRead, .markUnread, .flag, .move, .reportJunk, .reportPhishing, .notJunk,
            .blockSender: nil
        }
    }
}

/// What the menu bar's mail commands act on in the window in front: the conversation open there
/// (beside the list, or in a window of its own), what each command is enabled for, and how it is done.
/// Two are the same when they act on the same subject with the same commands enabled, whatever
/// closure a redraw made: a redraw is then no change of the menu bar's focused values, which would
/// make the main menu again on every update.
public struct MailCommandTarget: Equatable {
    public let actions: MailActions
    /// What the commands act on (the rows chosen); a focused value names it, or its `owner`.
    let subject: AnyHashable?
    /// The model the commands act through (an open conversation's), held so that it stays itself
    /// while compared: no other can take its place in memory.
    let owner: AnyObject?
    let perform: @MainActor (MailCommand) -> Void

    init(
        actions: MailActions, subject: AnyHashable? = nil, owner: AnyObject? = nil,
        perform: @escaping @MainActor (MailCommand) -> Void
    ) {
        self.actions = actions
        self.subject = subject
        self.owner = owner
        self.perform = perform
    }

    public static func == (lhs: MailCommandTarget, rhs: MailCommandTarget) -> Bool {
        lhs.actions == rhs.actions && lhs.subject == rhs.subject && lhs.owner === rhs.owner
    }

    // swiftlint:disable cyclomatic_complexity
    /// Whether `command` can be given now.
    public func allows(_ command: MailCommand) -> Bool {
        switch command {
        case .reply: actions.canReply
        case .replyAll: actions.canReplyAll
        case .forward: actions.canForward
        case .delete: actions.canDelete
        case .archive: actions.canArchive
        case .markRead: actions.canMarkRead
        case .markUnread: actions.canMarkUnread
        case .flag: actions.canFlag
        case .move: actions.canMove
        case .reportJunk, .reportPhishing, .notJunk: command == .notJunk ? actions.canNotJunk : actions.canReport
        case .blockSender: actions.canBlock
        }
    }
    // swiftlint:enable cyclomatic_complexity

    /// Gives `command`, when it is enabled.
    @MainActor public func callAsFunction(_ command: MailCommand) {
        guard allows(command) else { return }
        perform(command)
    }
}

extension FocusedValues {
    /// The mail commands of the window in front; nil where no conversation is open.
    @Entry public var mailCommands: MailCommandTarget?
}
