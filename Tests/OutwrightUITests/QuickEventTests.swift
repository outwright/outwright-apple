// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// The Mac's quick event: a slot clicked in the calendar opens a small editor beside it, whose More
/// options carries what is typed into the full editor. What is typed in it is never lost unasked.
@MainActor @Suite struct QuickEventTests {
    private func opened(_ app: AppModel, title: String? = nil) throws -> EventEditorModel {
        app.showQuickEvent(start: stockholmTime(day: 12, 16, 30))
        let draft = try #require(app.quickEvent?.draft)
        if let title { draft.details.title = title }
        return draft
    }

    @Test func aSlotClickedOpensTheQuickEventThere() {
        let app = AppModel()
        let start = stockholmTime(day: 12, 16, 30)
        app.showQuickEvent(start: start)
        #expect(app.quickEvent?.start == start)
        #expect(app.eventEditor == nil)
        // Work may be under way in it: a reminder tapped waits for it.
        #expect(app.holdsWork)
        app.showEvent(EventRequest(event: "e1", occurrence: nil))
        #expect(app.eventToShow == nil)
        app.closeQuickEvent()
        #expect(app.quickEvent == nil)
        #expect(app.eventToShow?.event == "e1")
    }

    @Test func moreOptionsCarriesWhatIsTypedIntoTheEditor() throws {
        let app = AppModel()
        let draft = try opened(app, title: "Dentist")
        app.moreOptions(draft)
        #expect(app.quickEvent == nil)
        #expect(app.eventEditor?.draft === draft)
        #expect(app.eventEditor?.draft?.details.title == "Dentist")
    }

    @Test func quitAsksAboutWhatIsTypedUntilItCloses() throws {
        let app = AppModel()
        _ = try opened(app, title: "Dentist")
        #expect(app.unsavedEditorCount == 1)
        app.closeQuickEvent()
        #expect(app.unsavedEditorCount == 0)
    }

    @Test func anotherSlotClickedKeepsAQuickEventWithWorkInIt() throws {
        let app = AppModel()
        let draft = try opened(app, title: "Dentist")
        app.showQuickEvent(start: stockholmTime(day: 14, 9))
        #expect(app.quickEvent?.draft === draft)

        app.closeQuickEvent()
        let empty = try opened(app)
        app.showQuickEvent(start: stockholmTime(day: 14, 9))
        #expect(app.quickEvent?.draft !== empty)
        #expect(app.quickEvent?.start == stockholmTime(day: 14, 9))
        #expect(app.unsavedEditorCount == 0)
    }

    /// The calendar moved away from its slot (another week, another tab): work goes on in the full
    /// editor, and an empty one closes.
    @Test func aQuickEventLeftBehindGoesToTheEditorOrCloses() throws {
        let app = AppModel()
        let draft = try opened(app, title: "Dentist")
        app.quickEventLeftView()
        #expect(app.quickEvent == nil)
        #expect(app.eventEditor?.draft === draft)

        app.eventEditor = nil
        _ = try opened(app)
        app.quickEventLeftView()
        #expect(app.quickEvent == nil && app.eventEditor == nil)
    }

    /// The toolbar's New event over a quick event: one editor, never two.
    @Test func newEventOverAQuickEventIsOneEditor() throws {
        let app = AppModel()
        let draft = try opened(app, title: "Dentist")
        app.showNewEvent()
        #expect(app.quickEvent == nil)
        #expect(app.eventEditor?.draft === draft)

        app.eventEditor = nil
        _ = try opened(app)
        app.showNewEvent()
        #expect(app.quickEvent == nil)
        #expect(app.eventEditor != nil && app.eventEditor?.draft == nil)
    }

    /// An editor waiting for a sheet opens once the quick event has closed, not over it.
    @Test func aWaitingEditorOpensAfterTheQuickEvent() throws {
        let app = AppModel()
        _ = try opened(app)
        app.pendingEventEditor = EventEditorRequest(editing: EventRequest(event: "e1", occurrence: nil))
        app.openPending()
        #expect(app.eventEditor == nil)
        app.closeQuickEvent()
        #expect(app.eventEditor?.editing?.event == "e1")
    }

    @Test func quittingClosesTheQuickEvent() {
        let app = AppModel()
        app.showQuickEvent(start: stockholmTime(day: 12, 9))
        app.closeSheetsForQuit()
        #expect(app.quickEvent == nil)
    }

    /// An address typed and not yet taken is work too.
    @Test func anAddressBeingTypedIsAChange() throws {
        let app = AppModel()
        let draft = try opened(app)
        draft.typing = "bo@exa"
        #expect(draft.hasChanges)
    }

    /// A load the editor gave up on (More options while it read) is read again by the full editor.
    @Test func aCancelledLoadIsNotLoaded() async throws {
        let fixture = try await CalendarFixture.make()
        let model = EventEditorModel(
            app: fixture.app, editing: nil, day: nil, start: fixture.at(day: 12, 9), calendar: phoneCalendar(),
            now: { calendarNow })
        let task = Task { await model.load() }
        task.cancel()
        await task.value
        #expect(!model.loaded)
        await model.load()
        #expect(model.loaded && model.calendar != nil)
    }
}
