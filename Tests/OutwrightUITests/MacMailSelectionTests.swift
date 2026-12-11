// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// A row of the list: a conversation of its own unless `thread` is given.
private func row(_ id: String, thread: String? = nil, account: String = "a1", unread: Bool = false) -> MailRow {
    MailRow(
        id: id, thread: thread ?? "t-\(id)", account: account, folder: "inbox",
        date: Date(timeIntervalSince1970: 1_800_000_000), from: MailAddress(email: "bo@example.org"), unread: unread)
}

/// The Mac list's selection and the reading pane beside it.
@MainActor @Suite struct MacMailSelectionTests {
    /// A selection over the rows, with `chosen` selected.
    private func selection(_ rows: [MailRow], chosen: Set<String>) -> MacMailSelection {
        let selection = MacMailSelection()
        selection.rowsChanged(rows)
        selection.rows = chosen
        return selection
    }

    @Test func deletingTheOpenConversationSelectsTheNextRow() {
        let selection = selection([row("a"), row("b"), row("c")], chosen: ["b"])
        #expect(selection.conversation == "b")
        selection.rowsChanged([row("a"), row("c")])
        #expect(selection.conversation == "c")
        #expect(selection.rows == ["c"])
        // The last row going: the one before it.
        selection.rowsChanged([row("a")])
        #expect(selection.conversation == "a")
    }

    /// The open conversation's row scrolled far out of the list's window has not left the list: it stays
    /// chosen and open.
    @Test func aChosenRowScrolledAwayStaysChosen() {
        let selection = selection([row("a"), row("b"), row("c")], chosen: ["a"])
        selection.rowsChanged([row("b"), row("c")], scrolledAway: ["a"])
        #expect(selection.conversation == "a")
        #expect(selection.rows == ["a"])
    }

    @Test func deletingTheLastRowEmptiesTheDetail() {
        let selection = selection([row("a")], chosen: ["a"])
        selection.rowsChanged([])
        #expect(selection.conversation == nil)
        #expect(selection.rows.isEmpty)
    }

    @Test func selectingSeveralRowsShowsNoConversationAndEnablesBulkActionsOnly() {
        let rows = [row("a", unread: true), row("b"), row("c")]
        let selection = selection(rows, chosen: ["a", "b"])
        #expect(selection.conversation == nil)
        let actions = selection.actions(drafts: [])
        #expect(!actions.canReply && !actions.canReplyAll && !actions.canForward)
        #expect(actions.canDelete && actions.canArchive && actions.canMove && actions.canFlag)
        #expect(actions.canMarkRead)
        // Rows of two accounts cannot be moved together: each account has its own folders.
        let mixed = self.selection([row("a"), row("x", account: "a2")], chosen: ["a", "x"])
        #expect(!mixed.actions(drafts: []).canMove)
        #expect(mixed.actions(drafts: []).canDelete)
        // Nothing chosen: nothing but New.
        let none = self.selection(rows, chosen: [])
        #expect(!none.actions(drafts: []).canDelete && !none.actions(drafts: []).canFlag)
    }

    @Test func severalSelectedRowsGoingSelectTheNextRow() {
        let selection = selection([row("a"), row("b"), row("c"), row("d")], chosen: ["b", "c"])
        selection.rowsChanged([row("a"), row("d")])
        #expect(selection.rows == ["d"])
        #expect(selection.conversation == "d")
    }

    @Test func aRowArrivingDuringSelectionDoesNotMoveIt() {
        let selection = selection([row("a"), row("b"), row("c")], chosen: ["b"])
        selection.rowsChanged([row("new"), row("a"), row("b"), row("c")])
        #expect(selection.conversation == "b")
        #expect(selection.rows == ["b"])
    }

    @Test func aReplyKeepsItsConversationSelected() {
        let selection = selection([row("a"), row("b", thread: "t9"), row("c")], chosen: ["b"])
        // The reply is the conversation's newest message now, so its row's id is the reply's.
        selection.rowsChanged([row("b2", thread: "t9"), row("a"), row("c")])
        #expect(selection.conversation == "b2")
    }
}

/// The Mac list's commands on the rows chosen, without the phone's selection mode.
@MainActor @Suite struct MacListCommandsTests {
    @Test func theRowsChosenAreFlaggedThenUnflaggedAndMarkedReadAtOnce() async throws {
        var account = ""
        var first = ""
        var second = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            first = await mail.add(account, flagged: true)
            second = await mail.add(account)
        }
        let defaults = try #require(UserDefaults(suiteName: "mac-list-\(UUID().uuidString)"))
        let inbox = InboxModel(app: world.app, scope: .allAccounts, defaults: defaults)
        await inbox.settled()
        // One of the two flagged: Flag flags both.
        inbox.toggleFlag([first, second])
        await inbox.settled()
        #expect(await world.mail.message(first)?.flagged == true)
        #expect(await world.mail.message(second)?.flagged == true)
        // Both flagged: Flag takes both flags away.
        inbox.toggleFlag([first, second])
        await inbox.settled()
        #expect(await world.mail.message(first)?.flagged == false)
        #expect(await world.mail.message(second)?.flagged == false)
        inbox.markRead([second], true)
        await inbox.settled()
        #expect(await world.mail.message(second)?.unread == false)
        #expect(await world.mail.message(first)?.unread == true)
        // Nothing went through the undo window, and selection mode never started.
        #expect(inbox.pending.current == nil)
        #expect(!inbox.isSelecting)
    }
}
#endif
