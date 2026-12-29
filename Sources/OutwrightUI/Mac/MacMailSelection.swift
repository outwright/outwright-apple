// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
public import Observation
public import OutwrightClient

/// The Mac list's selection and what the reading pane beside it shows: one row chosen opens its
/// conversation there; several chosen show none and are acted on together. When the open row
/// leaves the list (deleted, moved, archived), the next row is chosen, else the one before it, and
/// with none left the pane is empty; a reply to the open conversation keeps it chosen, and a row
/// that arrives meanwhile moves nothing.
@MainActor @Observable
public final class MacMailSelection {
    /// The chosen rows, by id.
    public var rows: Set<String> = [] {
        didSet {
            guard rows != oldValue else { return }
            if choice != nil { choice = nil }
            keepChosenRows()
        }
    }
    /// The message of the open conversation the reading pane goes to, chosen under its row; nil for
    /// the conversation as it opens. Another choice in the list lets go of it.
    public private(set) var choice: MessageChoice?
    @ObservationIgnored private var choices = 0
    public var message: String? { choice?.message }

    /// A message chosen under the open conversation's row; chosen again, it is another choice, so the
    /// pane goes back to it.
    public func choose(_ message: String) {
        choices &+= 1
        choice = MessageChoice(message: message, number: choices)
    }
    /// The list's rows as last seen, in order.
    public private(set) var listed: [MailRow] = []

    public init() {}

    /// The conversation open in the reading pane: the one row chosen.
    public var conversation: String? { rows.count == 1 ? rows.first : nil }

    /// The chosen rows as the list has them, in its order: kept as the choice and the list change,
    /// so the toolbar and the menu bar never look through the list. A chosen row the list let go of
    /// (scrolled far away) is kept as it was last listed, so they act on it too.
    public private(set) var chosenRows: [MailRow] = []

    private func keepChosenRows() {
        guard !rows.isEmpty else {
            if !chosenRows.isEmpty { chosenRows = [] }
            return
        }
        var chosen = listed.filter { rows.contains($0.id) }
        if chosen.count < rows.count {
            let shown = Set(chosen.map(\.id))
            chosen += chosenRows.filter { rows.contains($0.id) && !shown.contains($0.id) }
            chosen.sort(by: DayGrouping.before)
        }
        if chosen != chosenRows { chosenRows = chosen }
    }

    /// The list changed to `remaining`; `scrolledAway` are rows the list let go of because they were
    /// scrolled far out of view, which have not left it: chosen, they stay chosen.
    public func rowsChanged(_ remaining: [MailRow], scrolledAway: Set<String> = []) {
        defer {
            listed = remaining
            keepChosenRows()
        }
        guard !rows.isEmpty else { return }
        let ids = Set(remaining.map(\.id))
        let kept = rows.intersection(ids).union(rows.intersection(scrolledAway))
        // A conversation's row takes the id of its newest message: a reply keeps it chosen.
        let followed = rows.subtracting(ids).compactMap { gone in
            listed.first { $0.id == gone }.flatMap { old in
                remaining.first { $0.thread == old.thread && $0.account == old.account }?.id
            }
        }
        let now = kept.union(followed)
        guard now.isEmpty else {
            rows = now
            return
        }
        // Every chosen row went: the next one after the last of them, else the nearest before.
        let order = listed.map(\.id)
        let last = order.last { rows.contains($0) }
        rows = PaneSelection.following(last, old: order, new: remaining.map(\.id)).map { [$0] } ?? []
    }

    /// What the commands may do with the chosen rows (`drafts`: the Drafts folders, whose mail is
    /// written on, not answered).
    public func actions(drafts: Set<String>, junk: Set<String> = [], own: Set<String> = []) -> MailActions {
        MailActions(
            selection: MailSelection(rows: chosenRows, draftFolders: drafts, junkFolders: junk, ownAddresses: own))
    }
}
#endif

#if os(macOS)
public import Foundation

extension PendingMail {
    /// Edit › Undo (⌘Z) on `manager` for the move or delete waiting out its undo window, as Undo in
    /// its bar: there, named as the bar names it, while one waits; gone once it has gone. The window
    /// follows the batch wherever it was made (the list, a search result's conversation), whatever
    /// is in view.
    /// Redo (⇧⌘Z) stages the batch again, while nothing else was staged since.
    @MainActor public func followUndo(on manager: UndoManager?) {
        guard let manager else { return }
        guard let text = current?.text else {
            // Just undone: the redo the undo left stays on the manager that undid it.
            if !canRedo || undoneOn != ObjectIdentifier(manager) { manager.removeAllActions(withTarget: self) }
            return
        }
        manager.removeAllActions(withTarget: self)
        registerUndo(on: manager, named: text)
    }

    @MainActor private func registerUndo(on manager: UndoManager, named text: String) {
        manager.registerUndo(withTarget: self) { pending in
            pending.undo()
            pending.undoneOn = ObjectIdentifier(manager)
            manager.registerUndo(withTarget: pending) { pending in
                pending.redo()
                pending.registerUndo(on: manager, named: text)
            }
            manager.setActionName(text)
        }
        manager.setActionName(text)
    }
}
#endif
