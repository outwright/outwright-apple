// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// The Mac window's Calendar and Contacts sections.
@MainActor @Suite struct MacCalendarContactsTests {
    @Test func theToolbarsViewChoiceChangesTheCalendarRange() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        MacCalendarViews.prepare(model)
        model.anchorDay = fixture.at(day: 11, 12)
        var shown: [CalendarMode: Int] = [:]
        for mode in MacCalendarViews.modes {
            model.mode = mode
            await model.settled()
            shown[mode] = model.days.count
        }
        #expect(shown[.day] == 1)
        #expect(shown[.workWeek] == 5)
        #expect(shown[.week] == 7)
        // A month is its weeks, whole.
        #expect((shown[.month] ?? 0) >= 28 && (shown[.month] ?? 0) % 7 == 0)
        // The Mac's window is never a phone on its side: the view chosen is the view shown.
        #expect(!model.isLandscape)
    }

    @Test func selectingAnEventShowsItsDetailsNotAnEditor() async throws {
        let fixture = try await CalendarFixture.make()
        let app = fixture.app
        let navigation = MacNavigation(app: app, drawer: DrawerModel(app: app, selected: nil))
        let request = EventRequest(event: try await fixture.timed("Dentist", day: 12, 9), occurrence: nil)
        navigation.select(section: .calendar)
        app.eventToShow = request
        // In the calendar its details stand in the detail pane, not in a sheet, and no editor opens.
        #expect(navigation.eventInPane == request)
        #expect(navigation.eventSheet == nil)
        #expect(app.eventEditor == nil)
        // A reminder's event, from Mail: the calendar comes to the front with it in the pane.
        navigation.select(section: .mail)
        app.eventToShow = nil
        app.showEvent(request)
        #expect(navigation.section == .calendar)
        #expect(navigation.eventInPane == request)
        #expect(navigation.eventSheet == nil)
        // An event shown elsewhere (an invitation in a message window, a search result in Mail) is a sheet.
        app.selectedTab = .mail
        #expect(navigation.eventInPane == nil)
        #expect(navigation.eventSheet == request)
    }

    @Test func theDetailsInThePaneEmptyThePaneAndOpenNoSheet() async throws {
        let fixture = try await CalendarFixture.make()
        let app = fixture.app
        let navigation = MacNavigation(app: app, drawer: DrawerModel(app: app, selected: nil))
        let request = EventRequest(event: try await fixture.timed("Dentist", day: 12, 9), occurrence: nil)
        navigation.select(section: .calendar)
        app.eventToShow = request
        var closed = 0
        // As the window's pane has them: what the details close (after a delete, a decline, Email
        // attendees, a person) is the pane.
        let details = EventDetailsView(app: app, request: request) {
            closed += 1
            app.eventToShow = nil
        }
        details.close()
        #expect(closed == 1)
        #expect(navigation.eventInPane == nil)
        #expect(navigation.eventSheet == nil)
    }

    @Test func deletingTheOpenContactSelectsTheNextOne() async throws {
        let contacts = try await ContactsWorld.make()
        let bo = await contacts.add("Bo", in: contacts.books[0])
        let cy = await contacts.add("Cy", in: contacts.books[0])
        let dan = await contacts.add("Dan", in: contacts.books[0])
        let model = ContactsModel(app: contacts.app)
        model.reload()
        await model.settled()
        // The Mac's contact list chooses by the model's selection; its card stands in the detail pane.
        model.selected = cy
        await contacts.mail.changeContacts { $0.remove(cy) }
        model.reload()
        await model.settled()
        #expect(model.selected == dan)
        // The last one going: the one before it.
        await contacts.mail.changeContacts { $0.remove(dan) }
        model.reload()
        await model.settled()
        #expect(model.selected == bo)
    }

    @Test func aCalendarSelectionSurvivesAnAccountSync() async throws {
        let fixture = try await CalendarFixture.make()
        let app = fixture.app
        let model = await fixture.model()
        let navigation = MacNavigation(app: app, drawer: DrawerModel(app: app, selected: nil), calendar: model)
        let work = try await fixture.calendar("Work")
        let home = try await fixture.calendar("Home")
        navigation.toggle(calendar: work)
        #expect(!navigation.calendarSelection.contains(work))
        #expect(navigation.calendarSelection.contains(home))
        // A sync of the account reads the calendars again: the choice stays.
        await fixture.world.engine.broadcast("calendar", .object(["account": .string(fixture.anna)]))
        await app.pullCalendars()
        model.reload()
        await model.settled()
        #expect(!navigation.calendarSelection.contains(work))
        #expect(navigation.calendarSelection.contains(home))
    }
}
#endif
