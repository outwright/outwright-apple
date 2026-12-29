// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
public import SwiftUI

/// A key the Mac window answers: Delete, Return, ⌘F, Escape and the arrows.
public enum MacKey: Sendable { case delete, open, find, escape, next, previous }

/// Where the key is pressed: the list's rows in order and those chosen, and whether the search
/// field holds a search.
public struct MacKeyState: Sendable {
    public var rows: [String]
    public var selection: Set<String>
    public var searching: Bool

    public init(rows: [String], selection: Set<String>, searching: Bool) {
        self.rows = rows
        self.selection = selection
        self.searching = searching
    }
}

/// What a key does.
public enum MacKeyEffect: Equatable, Sendable {
    case none
    /// Delete these rows (through the undo window).
    case delete(Set<String>)
    /// Open the message in a window of its own.
    case openWindow(String)
    case focusSearch
    /// Empty the search field and show the folder again; the list's selection stays.
    case leaveSearch
    /// Choose this row alone.
    case select(String)
}

/// The Mac window's keys as Mac lists answer them. Delete, Return and the arrows come here only from
/// the list (`onDeleteCommand` and the list's own keys), so a text field keeps them. Delete on the
/// list deletes what is chosen, Return opens the one chosen in a window, ⌘F goes to the search field, Escape leaves the
/// search keeping the list's selection, and the arrows move the selection and stop at the ends.
public enum MacKeyboard {
    public static func handle(_ key: MacKey, in state: MacKeyState) -> MacKeyEffect {
        switch key {
        case .find: return .focusSearch
        case .escape: return state.searching ? .leaveSearch : .none
        case .delete, .open, .next, .previous:
            return onList(key, in: state)
        }
    }

    private static func onList(_ key: MacKey, in state: MacKeyState) -> MacKeyEffect {
        switch key {
        case .delete:
            return state.selection.isEmpty ? .none : .delete(state.selection)
        case .open:
            guard state.selection.count == 1, let id = state.selection.first else { return .none }
            return .openWindow(id)
        case .next:
            guard let last = state.rows.lastIndex(where: state.selection.contains) else {
                return state.rows.first.map(MacKeyEffect.select) ?? .none
            }
            let next = state.rows.index(after: last)
            return next < state.rows.endIndex ? .select(state.rows[next]) : .none
        case .previous:
            guard let first = state.rows.firstIndex(where: state.selection.contains) else {
                return state.rows.last.map(MacKeyEffect.select) ?? .none
            }
            return first > state.rows.startIndex ? .select(state.rows[state.rows.index(before: first)]) : .none
        case .find, .escape:
            return .none
        }
    }
}

/// The list's keys for the menu bar's Next and Previous Message, which work wherever the focus is
/// in the window (the arrows are the list's own while it has the focus). Always the same, whatever
/// closure a redraw makes, so a redraw is no change of the menu's focused values.
public struct MacListKeys: Equatable {
    let press: @MainActor (MacKey) -> Void

    @MainActor public func callAsFunction(_ key: MacKey) { press(key) }

    public static func == (lhs: MacListKeys, rhs: MacListKeys) -> Bool { true }
}

extension FocusedValues {
    /// The mail list of the Mac window in front.
    @Entry public var macListKeys: MacListKeys?
}

extension MacKeyboard {
    /// The row after or before `shown` among `rows`: nil at the ends, and for a row no longer there.
    public static func neighbour(_ key: MacKey, of shown: String, in rows: [String]) -> String? {
        guard rows.contains(shown) else { return nil }
        if case .select(let row) = handle(key, in: MacKeyState(rows: rows, selection: [shown], searching: false)) {
            return row
        }
        return nil
    }
}

extension AppModel {
    /// Next or Previous Message in a message's own window: the window shows the row after or before
    /// its message in the main window's list, and stays as it is at either end.
    public func showNeighbour(_ key: MacKey, inMessageWindow id: UUID) {
        guard let index = messageWindows.firstIndex(where: { $0.id == id }),
            let shown = messageWindows[index].message,
            let next = MacKeyboard.neighbour(key, of: shown, in: mailListed?() ?? [])
        else { return }
        messageWindows[index] = MessageRequest(id: id, message: next, account: messageWindows[index].account)
    }

    /// Next or Previous Message over search's results: the message found after or before the one
    /// open beside them (the first or the last while none is).
    public func showNeighbourResult(_ key: MacKey, of search: SearchModel) {
        let found = search.results.compactMap { $0.message?.id }
        let next: String?
        if let shown = searchSelection, found.contains(shown) {
            next = MacKeyboard.neighbour(key, of: shown, in: found)
        } else {
            next = key == .previous ? found.last : found.first
        }
        guard let next else { return }
        search.opened(next)
        openSearchResult(next)
    }

    /// Search (⌘F) from a message's own window: the main window's search field.
    public func searchInMainWindow() {
        searchWaits = true
        mainWindowRequests &+= 1
    }
}
#endif
