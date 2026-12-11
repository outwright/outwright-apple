// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Testing

@testable import OutwrightUI

/// The calendar in landscape: a week, or a work week, around the anchor.
@MainActor @Suite struct CalendarWeekTests {
    /// The days shown, as day-of-month numbers.
    private func shownDays(_ model: CalendarModel, _ locale: String = "sv_SE") -> [Int] {
        model.days.map { phoneCalendar(locale).component(.day, from: $0.day) }
    }

    private func landscape(_ fixture: CalendarFixture, _ locale: String = "sv_SE", anchor day: Int) async -> CalendarModel {
        let model = await fixture.model(locale)
        model.anchorDay = fixture.at(day: day, 12)
        model.isLandscape = true
        await model.settled()
        return model
    }

    @Test func landscapeWeekStartsOnTheLocalesFirstWeekday() async throws {
        let model = await landscape(try await CalendarFixture.make(), anchor: 11)
        await model.settled()
        #expect(shownDays(model) == [9, 10, 11, 12, 13, 14, 15])
    }

    @Test func landscapeWeekFollowsASundayFirstLocale() async throws {
        let model = await landscape(try await CalendarFixture.make(), "en_US", anchor: 11)
        await model.settled()
        #expect(shownDays(model, "en_US") == [8, 9, 10, 11, 12, 13, 14])
    }

    @Test func workWeekIsMondayToFriday() async throws {
        let model = await landscape(try await CalendarFixture.make(), "en_US", anchor: 11)
        model.weekMode = .workWeek
        await model.settled()
        #expect(shownDays(model, "en_US") == [9, 10, 11, 12, 13])
    }

    @Test func workWeekOnASundayShowsThatMondaysWeek() async throws {
        let model = await landscape(try await CalendarFixture.make(), anchor: 15)
        model.weekMode = .workWeek
        await model.settled()
        #expect(shownDays(model) == [9, 10, 11, 12, 13])
    }

    @Test func weekCrossesAClockChange() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        let calendar = phoneCalendar()
        // The clocks go back on Sunday 25 October 2026 in Stockholm.
        model.anchorDay = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 12)))
        model.isLandscape = true
        await model.settled()
        #expect(shownDays(model) == [19, 20, 21, 22, 23, 24, 25])
        await model.settled()
        #expect(model.days.allSatisfy { calendar.component(.hour, from: $0.day) == 0 })
    }

    @Test func weekCrossesAMonth() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        model.anchorDay = try #require(
            phoneCalendar().date(from: DateComponents(year: 2026, month: 10, day: 28, hour: 12)))
        model.isLandscape = true
        await model.settled()
        #expect(shownDays(model) == [26, 27, 28, 29, 30, 31, 1])
    }

    @Test func workWeekOnASaturdayShowsThatMondaysWeek() async throws {
        let model = await landscape(try await CalendarFixture.make(), anchor: 14)
        model.weekMode = .workWeek
        await model.settled()
        #expect(shownDays(model) == [9, 10, 11, 12, 13])
    }

    @Test func swipeMovesAWeekInLandscape() async throws {
        let model = await landscape(try await CalendarFixture.make(), anchor: 11)
        model.step(1)
        await model.settled()
        #expect(shownDays(model) == [16, 17, 18, 19, 20, 21, 22])
    }

    @Test func turningBackShowsThePortraitViewOnTheSameDates() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        model.mode = .threeDay
        model.anchorDay = fixture.at(day: 11, 12)
        model.isLandscape = true
        model.step(1)
        model.isLandscape = false
        #expect(model.mode == .threeDay)
        await model.settled()
        #expect(shownDays(model) == [18, 19, 20])
    }

    @Test func everyPortraitViewTurnsIntoTheWeek() async throws {
        let fixture = try await CalendarFixture.make()
        for mode in CalendarMode.allCases {
            let model = await fixture.model()
            model.mode = mode
            model.anchorDay = fixture.at(day: 11, 12)
            model.isLandscape = true
            #expect(model.showsWeek)
            await model.settled()
            #expect(shownDays(model) == [9, 10, 11, 12, 13, 14, 15])
        }
    }

    @Test func regularWidthDefaultsToWeek() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await fixture.model()
        #expect(!model.offeredModes.contains(.week))
        model.isRegularWidth = true
        #expect(model.mode == .week)
        #expect(model.showsWeek)
        await model.settled()
        #expect(model.days.count == 7)
        #expect(model.offeredModes.contains(.week) && model.offeredModes.contains(.workWeek))
        model.mode = .workWeek
        await model.settled()
        #expect(model.days.count == 5)
        // A view once chosen is kept, on a wide screen as well.
        let defaults = freshDefaults()
        await fixture.model(defaults: defaults).mode = .day
        let chosen = await fixture.model(defaults: defaults)
        chosen.isRegularWidth = true
        #expect(chosen.mode == .day)
    }
}
