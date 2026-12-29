// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightClient

/// The calendar's events opened over the app: the editor, and an event's details.
extension AppModel {
    /// Opens the editor for a new event on the day (today when none), or at the time tapped.
    /// Over the Mac's quick event, its work goes on in the editor instead, or the empty one closes.
    public func showNewEvent(day: Date? = nil, start: Date? = nil) {
        if let open = quickEvent {
            guard !open.draft.hasChanges else { return moreOptions(open.draft) }
            editorClosed(open.draft)
            quickEvent = nil
        }
        eventEditor = EventEditorRequest(day: day, start: start)
    }

    /// Opens the editor for the event shown, once its details have closed.
    func edit(_ request: EventRequest, scope: EventScope) {
        pendingEventEditor = EventEditorRequest(editing: request, scope: scope)
        eventToShow = nil
    }

    /// A reminder was tapped: its event's details open over the Calendar tab. A sheet with nothing
    /// unsaved in it (a person card, help, a screen's filter or picker) closes first; over compose, the
    /// contact editor, the event editor, search, settings or add account (work under way) the event
    /// waits until that sheet is closed.
    public func showEvent(_ request: EventRequest) {
        selectedTab = .calendar
        isDrawerOpen = false
        if holdsWork {
            pendingEvent = request
        } else if personToShow != nil || isShowingHelp || usage.whatsNew != nil || usage.launchPrompt != nil
            || !openLocalSheets.isEmpty {
            pendingEvent = request
            (personToShow, isShowingHelp, usage.whatsNew, usage.launchPrompt) = (nil, false, nil, nil)
            if !openLocalSheets.isEmpty { localSheetCloses &+= 1 }
        } else {
            eventToShow = request
        }
    }
}
