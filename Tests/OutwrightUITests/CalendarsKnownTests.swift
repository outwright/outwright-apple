// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// Until the calendars have been read (at launch, before the engine answers), the tab neither says
/// there are none nor refuses a new event: it does not know yet.
@MainActor @Suite struct CalendarsKnownTests {
    @Test func beforeTheCalendarsAreReadNoneIsClaimed() async throws {
        let world = try await MailWorld.make(starts: false, prepare: { _ in }, { mail in
            let anna = await mail.addAccount("anna@example.org")
            await mail.changeCalendar { calendar in calendar.addCalendar("Work", account: anna, color: "#2F6FDB") }
        })
        let model = CalendarModel(app: world.app)
        await model.settled()
        #expect(!model.saysNoCalendars)
        #expect(!model.refusesNewEvents)
    }

    @Test func onceReadWithNoneTheyAreSaidToBeMissing() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
        let model = CalendarModel(app: world.app)
        model.reload()
        await model.settled()
        #expect(model.saysNoCalendars)
        #expect(model.refusesNewEvents)
    }

    @Test func onceReadWithOneNeitherIsSaid() async throws {
        let fixture = try await CalendarFixture.make()
        let model = CalendarModel(app: fixture.app)
        model.reload()
        await model.settled()
        #expect(!model.saysNoCalendars)
        #expect(!model.refusesNewEvents)
    }
}
