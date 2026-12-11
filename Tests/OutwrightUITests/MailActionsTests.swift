// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// A message in `folder`, `minutes` after a fixed moment.
private func message(_ id: String, folder: String = "inbox", minutes: Double = 0, unread: Bool = false) -> MailRow {
    MailRow(
        id: id, thread: "t1", account: "a1", folder: folder, date: Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60),
        from: MailAddress(email: "anna@example.org"), unread: unread)
}

@Suite struct MailActionsTests {
    @Test func noSelectionEnablesNothingButNew() {
        let actions = MailActions(selection: .none)
        #expect(!actions.canReply && !actions.canReplyAll && !actions.canForward)
        #expect(!actions.canDelete && !actions.canArchive && !actions.canMarkRead && !actions.canMarkUnread)
        #expect(actions.replyTarget == nil)
    }

    @Test func aMessageEnablesReplyForwardDeleteArchive() {
        let actions = MailActions(selection: MailSelection(conversation: [message("m1")]))
        #expect(actions.canReply && actions.canReplyAll && actions.canForward)
        #expect(actions.canDelete && actions.canArchive)
        #expect(actions.replyTarget == "m1")
        // Read already: it can be marked unread, not read.
        #expect(!actions.canMarkRead && actions.canMarkUnread)
        let unread = MailActions(selection: MailSelection(conversation: [message("m1", unread: true)]))
        #expect(unread.canMarkRead && !unread.canMarkUnread)
    }

    @Test func aDraftEnablesNoReply() {
        let draft = MailSelection(conversation: [message("m9", folder: "drafts")], draftFolders: ["drafts"])
        let actions = MailActions(selection: draft)
        #expect(!actions.canReply && !actions.canReplyAll && !actions.canForward)
        #expect(actions.replyTarget == nil)
        #expect(actions.canDelete)
    }

    @Test func aThreadSelectionActsOnItsLatestMessage() {
        let thread = MailSelection(
            conversation: [message("m3", minutes: 2), message("m1"), message("m2", minutes: 1),
                           message("m4", folder: "drafts", minutes: 3)],
            draftFolders: ["drafts"])
        let actions = MailActions(selection: thread)
        // The newest message that is not a draft is the one answered.
        #expect(actions.replyTarget == "m3")
        #expect(actions.canReply && actions.canForward)
    }

    @Test func severalChosenRowsAreActedOnButNotAnswered() {
        let rows = MailSelection(rows: [message("m1", unread: true), message("m2")])
        let actions = MailActions(selection: rows)
        #expect(!actions.canReply && !actions.canForward)
        #expect(actions.canDelete && actions.canArchive && actions.canMarkRead)
    }
}
