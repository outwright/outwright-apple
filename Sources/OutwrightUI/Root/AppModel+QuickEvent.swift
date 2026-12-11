// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The Mac's quick event, opened at the time of the slot clicked; the app holds its draft, so what is
/// typed in it outlives the popover.
struct QuickEventRequest: Identifiable, Equatable {
    let id = UUID()
    let start: Date
    let draft: EventEditorModel

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

extension AppModel {
    /// Opens the quick event beside the slot clicked, at its time (the Mac); one with work in it stays.
    func showQuickEvent(start: Date) {
        if let open = quickEvent {
            guard !open.draft.hasChanges else { return }
            editorClosed(open.draft)
        }
        let draft = EventEditorModel(app: self, editing: nil, day: nil, start: start)
        quickEvent = QuickEventRequest(start: start, draft: draft)
        editorOpened(draft)
    }

    /// The quick event closed: what waited for it opens.
    func closeQuickEvent() {
        if let open = quickEvent { editorClosed(open.draft) }
        quickEvent = nil
        openPending()
    }

    /// More options: the quick event's draft goes on in the full editor.
    func moreOptions(_ draft: EventEditorModel) {
        quickEvent = nil
        eventEditor = EventEditorRequest(draft: draft)
    }

    /// The calendar moved away from the quick event's slot: its work goes on in the full editor, and
    /// an empty one closes.
    func quickEventLeftView() {
        guard let open = quickEvent else { return }
        if open.draft.hasChanges { moreOptions(open.draft) } else { closeQuickEvent() }
    }
}
