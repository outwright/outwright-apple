// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The Mac window's keys: what each does where the focus is.
@MainActor @Suite struct MacKeyboardTests {
    private let rows = ["a", "b", "c"]

    private func state(_ selection: Set<String>, searching: Bool = false) -> MacKeyState {
        MacKeyState(rows: rows, selection: selection, searching: searching)
    }

    @Test func deleteOnTheListDeletesTheSelectionWithUndo() async throws {
        #expect(MacKeyboard.handle(.delete, in: state(["a", "c"])) == .delete(["a", "c"]))
        #expect(MacKeyboard.handle(.delete, in: state([])) == .none)
        // Through the list's commands: the engine's delete, waiting out the undo window, and Undo
        // brings the conversation back.
        var account = ""
        var first = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            first = await mail.add(account)
            await mail.add(account)
        }
        let defaults = try #require(UserDefaults(suiteName: "mac-keys-\(UUID().uuidString)"))
        let inbox = InboxModel(app: world.app, scope: .allAccounts, defaults: defaults)
        await inbox.settled()
        let selection = MacMailSelection()
        selection.rowsChanged(inbox.sections.flatMap(\.rows))
        selection.rows = [first]
        let commands = MacMailCommands(app: world.app, inbox: inbox, selection: selection)
        guard case .delete(let ids) = MacKeyboard.handle(.delete, in: MacKeyState(
            rows: selection.listed.map(\.id), selection: selection.rows, searching: false))
        else {
            Issue.record("Delete on the list did not delete")
            return
        }
        commands.delete(ids)
        await inbox.settled()
        #expect(!inbox.shows(first))
        #expect(world.app.pendingMail.current != nil)
        world.app.pendingMail.undo()
        await inbox.settled()
        try await world.until { inbox.shows(first) }
        #expect(inbox.shows(first))
        #expect(await world.mail.message(first)?.folder == world.mail.folder(account, .inbox))
    }

    @Test func returnOpensTheSelectedMessageInAWindow() {
        #expect(MacKeyboard.handle(.open, in: state(["b"])) == .openWindow("b"))
        // Several chosen, or none: nothing to open.
        #expect(MacKeyboard.handle(.open, in: state(["a", "b"])) == .none)
        #expect(MacKeyboard.handle(.open, in: state([])) == .none)
    }

    @Test func escapeLeavesTheSearchAndKeepsTheSelection() {
        #expect(MacKeyboard.handle(.escape, in: state(["b"], searching: true)) == .leaveSearch)
        // Not searching: Escape changes nothing, the selection stays.
        #expect(MacKeyboard.handle(.escape, in: state(["b"])) == .none)
        #expect(MacKeyboard.handle(.find, in: state(["b"])) == .focusSearch)
    }

    @Test func arrowsStopAtTheEnds() {
        #expect(MacKeyboard.handle(.next, in: state(["a"])) == .select("b"))
        #expect(MacKeyboard.handle(.previous, in: state(["b"])) == .select("a"))
        #expect(MacKeyboard.handle(.next, in: state(["c"])) == .none)
        #expect(MacKeyboard.handle(.previous, in: state(["a"])) == .none)
        // Nothing chosen: the first row going down, the last going up.
        #expect(MacKeyboard.handle(.next, in: state([])) == .select("a"))
        #expect(MacKeyboard.handle(.previous, in: state([])) == .select("c"))
        // Several chosen: on from the last of them, back from the first.
        #expect(MacKeyboard.handle(.next, in: state(["a", "b"])) == .select("c"))
        #expect(MacKeyboard.handle(.previous, in: state(["b", "c"])) == .select("a"))
    }
}
#endif

#if os(macOS)
/// Edit › Undo (⌘Z) takes back the move or delete waiting out its undo window.
@MainActor @Suite struct MacUndoTests {
    private func follow(_ pending: PendingMail, on manager: UndoManager) {
        manager.beginUndoGrouping()
        pending.followUndo(on: manager)
        manager.endUndoGrouping()
    }

    @Test func commandZTakesBackTheWaitingDeleteAndGoesWithIt() async throws {
        var account = ""
        var first = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            first = await mail.add(account)
        }
        let manager = UndoManager()
        manager.groupsByEvent = false
        let pending = world.app.pendingMail
        pending.stage([.archive([first])], hiding: [first], text: "Archived")
        follow(pending, on: manager)
        #expect(manager.canUndo)
        #expect(manager.undoActionName == "Archived")
        manager.undo()
        #expect(pending.current == nil)
        // Its window over (it reached the engine): Undo has nothing left of it.
        pending.stage([.archive([first])], hiding: [first], text: "Archived")
        follow(pending, on: manager)
        await pending.commitNow().value
        pending.followUndo(on: manager)
        #expect(!manager.canUndo)
        #expect(await world.mail.message(first)?.folder == world.mail.folder(account, .archive))
    }
}
#endif
