// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The event editor on the engine: what it opens with (`calendar.edit`), the pickers, and what it
/// saves (`calendar.save`). Opening an occurrence or the series and moving the series by the
/// occurrence's move are the engine's (its tests of `calendar.edit` and `calendar.save`).
@MainActor @Suite struct EventEditorModelTests {
    private func editor(
        _ fixture: CalendarFixture, editing: EventRequest? = nil, day: Date? = nil, start: Date? = nil,
        scope: EventScope = .event, now: @escaping () -> Date = { calendarNow }
    ) async -> EventEditorModel {
        let model = EventEditorModel(
            app: fixture.app, editing: editing, day: day, start: start, scope: scope, calendar: phoneCalendar(), now: now)
        await model.load()
        return model
    }

    private func saved(_ fixture: CalendarFixture) async throws -> [String: String] {
        try #require(await fixture.world.mail.calendar.saves.last)
    }

    /// The rule the last save gave in parts; nil for none.
    private func savedRule(_ fixture: CalendarFixture) async throws -> RecurrenceRule? {
        FakeCalendar.rule(try await saved(fixture)["rule_parts"])
    }

    private func days(_ weekdays: Int...) -> [WeekdayNum] { weekdays.map { WeekdayNum(weekday: $0) } }

    /// A series in Stockholm at 9 from `day` that repeats by `rule`, as the engine opens it: in parts,
    /// or only as `text` for a rule the app can't read.
    private func series(
        _ fixture: CalendarFixture, day: Int, month: Int = 11, rule: RecurrenceRule?, text: String? = nil,
        exceptions: Bool = false
    ) async throws -> String {
        let cal = try await fixture.calendar("Work")
        let date = String(format: "2026-%02d-%02d", month, day)
        let start = phoneCalendar().date(from: DateComponents(year: 2026, month: month, day: day, hour: 9)) ?? .distantPast
        let edit: [String: JSONValue] = [
            "calendar": .string(cal), "title": .string("Series"), "start": .string(date + "T09:00:00[Europe/Stockholm]"),
            "end": .string(date + "T10:00:00[Europe/Stockholm]"), "show_as": .string("busy"),
            "rule": text.map(JSONValue.string) ?? .null, "rule_parts": try JSONValue.of(rule),
            "series": .bool(true), "exceptions": .bool(exceptions), "zone": .string("Europe/Stockholm")
        ]
        return await fixture.change { calendar in
            let id = calendar.addEvent("Series", calendar: cal, start: start, extra: ["series": .bool(true)])
            calendar.edits[id] = edit
            return id
        }
    }

    private func whole(_ id: String) -> EventRequest { EventRequest(event: id, occurrence: nil) }

    @Test func newEventWhenTheCalendarsCannotBeReadSaysSo() async throws {
        let fixture = try await CalendarFixture.make()
        await fixture.world.mail.fail("calendar.list")
        let model = await editor(fixture)
        #expect(model.loadFailed)
    }

    @Test func aSecondSaveWhileTheFirstRunsSavesNothingMore() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        model.details.title = "Lunch"
        await fixture.world.mail.hold("calendar.save")
        let first = Task { try? await model.save(scope: .event) }
        try await waitUntil("the first save under way") { model.isSaving }
        #expect(!model.canSave)
        let second = Task { try? await model.save(scope: .event) }
        await fixture.world.mail.release("calendar.save")
        let id = await first.value
        #expect(id != nil)
        #expect(await second.value == id)
        #expect(!model.isSaving)
        #expect(await fixture.world.mail.calendar.saves.count == 1)
    }

    @Test func aSaveOfAChangedFormWhileTheFirstRunsSavesItAfterIt() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        model.details.title = "Lunch"
        await fixture.world.mail.hold("calendar.save")
        let first = Task { try? await model.save(scope: .event) }
        try await fixture.world.mail.whenHeld("calendar.save")
        model.details.title = "Dinner"
        let second = Task { try? await model.save(scope: .event) }
        await fixture.world.mail.release("calendar.save")
        let id = await first.value
        #expect(id != nil)
        #expect(await second.value == id)
        let saves = await fixture.world.mail.calendar.saves
        #expect(saves.count == 2)
        #expect(saves.last?["id"] == id)
        #expect(saves.last?["title"] == "Dinner")
    }

    /// A new event's save the engine did not answer may have made it: Save again makes no second one.
    @Test func aNewEventSaveNotAnsweredIsNotMadeAgain() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        model.details.title = "Lunch"
        await fixture.world.mail.fail("calendar.save", code: "not_answered")
        await #expect(throws: EventEditError.store) { _ = try await model.save(scope: .event) }
        await fixture.world.mail.succeed("calendar.save")
        await #expect(throws: EventEditError.store) { _ = try await model.save(scope: .event) }
        #expect(await fixture.world.mail.calendar.saves.isEmpty)
    }

    /// A new event's save whose connection closed after it was asked of the engine may have made it,
    /// as one not answered may; one closed before it went did nothing.
    @Test func aNewEventSaveCutOffAfterItWentIsNotMadeAgain() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        model.details.title = "Lunch"
        await fixture.world.mail.hold("calendar.save")
        let saving = Task { try? await model.save(scope: .event) }
        try await fixture.world.mail.whenHeld("calendar.save")
        await fixture.world.engine.close()
        #expect(await saving.value == nil)
        await fixture.world.mail.release("calendar.save")
        #expect(model.madeUnconfirmed)
    }

    @Test func aNewEventSaveCutOffBeforeItWentIsAPlainFailure() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        model.details.title = "Lunch"
        await fixture.world.engine.close()
        await #expect(throws: EventEditError.store) { _ = try await model.save(scope: .event) }
        #expect(!model.madeUnconfirmed)
    }

    @Test func newEventDefaultsToDefaultCalendarNextHalfHourAnd15Minutes() async throws {
        let fixture = try await CalendarFixture.make()
        let home = try await fixture.calendar("Home")
        await fixture.change { calendar in
            for index in calendar.calendars.indices {
                calendar.calendars[index]["default"] = .bool(calendar.calendars[index]["id"]?.string == home)
            }
        }
        let model = await editor(fixture)
        #expect(model.calendar == home)
        #expect(model.start == fixture.at(day: 10, 10, 30))
        #expect(model.end == fixture.at(day: 10, 11))
        #expect(model.details.reminder == 15)
        #expect(model.zone == stockholm)
        #expect(model.rule == nil)
        #expect(!model.isAllDay)
        #expect(model.canSave)

        let onDay = await editor(fixture, day: fixture.at(day: 14, 0))
        #expect(onDay.start == fixture.at(day: 14, 10, 30))
    }

    /// Thirty minutes from the next half hour, or from the slot tapped, in the account in view's calendar.
    @Test func newEventIsThirtyMinutesInTheAccountInView() async throws {
        let fixture = try await CalendarFixture.make()
        let inbox = await fixture.world.mail.folder(fixture.home, .inbox)
        fixture.app.scope = .folder(inbox)
        let model = await editor(fixture, now: { fixture.at(day: 10, 10, 47) })
        #expect(model.calendar == (try await fixture.calendar("Family")))
        #expect(model.start == fixture.at(day: 10, 11))
        #expect(model.end == fixture.at(day: 10, 11, 30))

        let tapped = await editor(fixture, start: fixture.at(day: 14, 9, 30))
        #expect(tapped.start == fixture.at(day: 14, 9, 30))
        #expect(tapped.end == fixture.at(day: 14, 10))

        // With every account in view, the default calendar.
        fixture.app.scope = .allAccounts
        #expect(await editor(fixture).calendar == (try await fixture.calendar("Work")))
    }

    @Test func testCreateEvent() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture, start: fixture.at(day: 12, 14))
        model.details.title = "  Dentist "
        model.details.place = "Main street 4"
        model.durationMinutes = 45
        let id = try await model.save(scope: .event)
        let sent = try await saved(fixture)
        #expect(sent["id"] == nil)
        #expect(sent["calendar"] == (try await fixture.calendar("Work")))
        #expect(sent["title"] == "Dentist" && sent["place"] == "Main street 4")
        #expect(sent["start"] == "2026-11-12T14:00:00[Europe/Stockholm]")
        #expect(sent["end"] == "2026-11-12T14:45:00[Europe/Stockholm]")
        #expect(sent["reminder"] == "15" && sent["rule"] == nil && sent["rule_parts"] == nil && sent["guests"] == nil)
        // It shows in the calendar as the engine holds it.
        let calendar = await fixture.model()
        let day = calendar.days.first { $0.day == stockholmTime(day: 12, 0) }
        #expect(day?.timed.map(\.event.id) == [id])
    }

    @Test func allDayHasNoReminder() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture, day: fixture.at(day: 14, 0))
        model.isAllDay = true
        #expect(model.details.reminder == nil)
        #expect(model.details.start == .date(year: 2026, month: 11, day: 14))
        #expect(model.details.end == .date(year: 2026, month: 11, day: 15))
        _ = try await model.save(scope: .event)
        let sent = try await saved(fixture)
        #expect(sent["reminder"] == nil)
        #expect(sent["start"] == "2026-11-14" && sent["end"] == "2026-11-14", "the engine's end is the last day")
    }

    /// All day on an event in another zone takes the day the event shows in its own zone (08:00 on
    /// the 11th in Auckland, the evening of the 10th in Stockholm, is the 11th).
    @Test func testAllDayUsesTheEventsZoneDay() async throws {
        let fixture = try await CalendarFixture.make()
        let cal = try await fixture.calendar("Work")
        let auckland = try #require(TimeZone(identifier: "Pacific/Auckland"))
        var there = phoneCalendar()
        there.timeZone = auckland
        let start = try #require(there.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 8)))
        let id = await fixture.change { calendar in
            let id = calendar.addEvent("Call", calendar: cal, start: start)
            calendar.edits[id] = [
                "calendar": .string(cal), "title": .string("Call"),
                "start": .string("2026-11-11T08:00:00[Pacific/Auckland]"),
                "end": .string("2026-11-11T09:00:00[Pacific/Auckland]"), "show_as": .string("busy")
            ]
            return id
        }
        let model = await editor(fixture, editing: whole(id))
        model.isAllDay = true
        #expect(model.details.start == .date(year: 2026, month: 11, day: 11))
        #expect(model.details.end == .date(year: 2026, month: 11, day: 12))
    }

    @Test func anAllDayEventOpensWithItsLastDay() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await fixture.allDay("Trip", day: 11, days: 2)
        let model = await editor(fixture, editing: whole(id))
        #expect(model.isAllDay)
        #expect(model.end == stockholmTime(day: 12, 0))
        _ = try await model.save(scope: .event)
        #expect(try await saved(fixture)["end"] == "2026-11-12")
    }

    @Test func readOnlyCalendarsAreNotOffered() async throws {
        let fixture = try await CalendarFixture.make()
        let anna = fixture.anna
        await fixture.change { $0.addCalendar("Holidays", account: anna, readOnly: true) }
        await fixture.change { $0.addCalendar("Published", account: nil) }
        let model = await editor(fixture)
        #expect(model.writableCalendars.map { $0.calendars.map(\.name) } == [["Home", "Work"], ["Family"]])
        #expect(model.writableCalendars.map(\.account.email) == ["anna@example.org", "home@example.org"])
    }

    @Test func endBeforeStartCannotBeSaved() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        model.end = model.start.addingTimeInterval(-1_800)
        #expect(!model.canSave)
        await #expect(throws: EventEditError.endBeforeStart) { _ = try await model.save(scope: .event) }
        // Moving the start keeps the length, so it can't put the end before it.
        model.end = model.start.addingTimeInterval(1_800)
        model.start = fixture.at(day: 10, 15)
        #expect(model.end == fixture.at(day: 10, 15, 30))
        #expect(model.canSave)
    }

    @Test func aRefusedSaveSaysSo() async throws {
        let fixture = try await CalendarFixture.make()
        await fixture.change { $0.failing["calendar.save"] = "not_editable" }
        let model = await editor(fixture)
        await #expect(throws: EventEditError.store) { _ = try await model.save(scope: .event) }
    }

    /// One occurrence is saved alone, named by its token, without the series' rule.
    @Test func editThisOccurrenceOnly() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .daily))
        let model = await editor(
            fixture, editing: EventRequest(event: id, occurrence: "20261111T080000Z"), scope: .occurrence("20261111T080000Z"))
        #expect(await fixture.world.commands("calendar.edit").last?.params
            == ["id": id, "occurrence": "20261111T080000Z", "scope": "occurrence"])
        #expect(!model.editsRule)
        model.details.title = "Moved stand-up"
        _ = try await model.save(scope: model.scope)
        let sent = try await saved(fixture)
        #expect(sent["scope"] == "occurrence" && sent["occurrence"] == "20261111T080000Z" && sent["rule"] == nil
            && sent["rule_parts"] == nil)
    }

    /// Changing the series' times or rule drops its exceptions, which the editor warns of first; its
    /// title alone does not.
    @Test func aSeriesTimeChangeWithExceptionsWarns() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .daily), exceptions: true)
        let model = await editor(fixture, editing: whole(id))
        model.details.title = "Planning"
        #expect(!model.dropsOverrides)
        model.start = fixture.at(day: 10, 10)
        #expect(model.dropsOverrides)
        let plain = await editor(fixture, editing: whole(try await series(fixture, day: 10, rule: RecurrenceRule(freq: .daily))))
        plain.start = fixture.at(day: 10, 10)
        #expect(!plain.dropsOverrides)
    }

    /// A series whose rule the editor cannot read keeps it on a save that does not touch the
    /// repeat; Never chosen then takes it away.
    @Test func testUnparsedRuleKeptOnSave() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await series(fixture, day: 10, rule: nil, text: "FREQ=MINUTELY;INTERVAL=30")
        let model = await editor(fixture, editing: whole(id))
        model.details.title = "Planning"
        _ = try await model.save(scope: .event)
        #expect(try await saved(fixture)["rule"] == "FREQ=MINUTELY;INTERVAL=30")
        #expect(try await saved(fixture)["rule_parts"] == nil)
        let again = await editor(fixture, editing: whole(id))
        again.repeatChoice = .weekly
        again.repeatChoice = .never
        _ = try await again.save(scope: .event)
        #expect(try await saved(fixture)["rule"] == nil)
        #expect(try await saved(fixture)["rule_parts"] == nil)
    }

    /// A custom repeat goes to the engine in parts and opens again as it was made.
    @Test func aCustomRepeatRoundTripsThroughTheEngine() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture, start: stockholmTime(day: 10, 9))
        var custom = try #require(model.customRepeat)
        custom.frequency = .weekly
        custom.interval = 2
        custom.weekdays = [2, 4]
        custom.end = .after(5)
        model.customRepeat = custom
        let made = try #require(model.rule)
        let id = try await model.save(scope: .event)
        let opened = await editor(fixture, editing: whole(id))
        #expect(opened.rule == made)
        #expect(opened.customRepeat == custom)
        #expect(!opened.hasChanges)
    }

    @Test func customRuleIsKeptWhenUntouched() async throws {
        let fixture = try await CalendarFixture.make()
        let custom = RecurrenceRule(freq: .weekly, count: 10, byDay: days(1, 3))
        let id = try await series(fixture, day: 10, rule: custom)
        let model = await editor(fixture, editing: whole(id))
        #expect(model.repeatChoice == .custom)
        model.details.title = "Planning"
        _ = try await model.save(scope: .event)
        #expect(try await savedRule(fixture) == custom)

        let plain = await editor(fixture)
        #expect(plain.repeatChoice == .never)
        plain.repeatChoice = .weekly
        #expect(plain.rule?.freq == .weekly)
        #expect(plain.repeatChoice == .weekly)
        plain.repeatChoice = .everyTwoWeeks
        #expect(plain.rule?.interval == 2)
        plain.repeatChoice = .custom
        #expect(plain.repeatChoice == .everyTwoWeeks, "custom is shown, never chosen")
    }

    @Test func peopleBecomeGuests() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        model.details.title = "Planning"
        model.people = [
            Address(name: "Maja Ek", email: "maja.ek@example.org"), Address(name: nil, email: "MAJA.EK@example.org"),
            Address(name: nil, email: "nils@example.org")
        ]
        _ = try await model.save(scope: .event)
        #expect(try await saved(fixture)["guests"] == "Maja Ek <maja.ek@example.org>, nils@example.org")
    }

    /// A new meeting can be organised from one of the extra addresses its calendar offers; left
    /// alone it is the account's own, and a calendar offering none (another account's, or a server
    /// sending only from the account's own) gives no choice.
    @Test func aMeetingIsOrganisedFromTheAddressChosen() async throws {
        let fixture = try await CalendarFixture.make()
        let work = try await fixture.calendar("Work")
        await fixture.change { calendar in
            for index in calendar.calendars.indices where calendar.calendars[index]["id"]?.string == work {
                calendar.calendars[index]["organizers"] = .array([.string("info@example.org")])
            }
        }
        let model = await editor(fixture)
        model.details.title = "Planning"
        #expect(!model.offersOrganizer, "no guests, no one to send from")
        model.people = [Address(name: nil, email: "nils@example.org")]
        #expect(model.offersOrganizer)
        #expect(model.organizers == ["info@example.org"])
        model.organizer = "info@example.org"
        _ = try await model.save(scope: .event)
        #expect(try await saved(fixture)["from"] == "info@example.org")

        let other = await editor(fixture)
        other.details.title = "Planning"
        other.people = [Address(name: nil, email: "nils@example.org")]
        _ = try await other.save(scope: .event)
        #expect(try await saved(fixture)["from"] == nil)

        let moved = await editor(fixture)
        moved.people = [Address(name: nil, email: "nils@example.org")]
        moved.organizer = "info@example.org"
        moved.calendar = try await fixture.calendar("Family")
        #expect(moved.organizers.isEmpty && !moved.offersOrganizer)
        moved.details.title = "Family"
        _ = try await moved.save(scope: .event)
        #expect(try await saved(fixture)["from"] == nil)
    }

    /// A meeting with more guests than the editor lists (the engine gives 100 and counts the rest):
    /// the editor says how many more there are, a save that leaves the people alone sends no guests
    /// (the engine keeps every one), and a change of the people goes as who was invited and who taken
    /// off, never as the list shown, so no guest the editor did not show is taken off.
    @Test func aMeetingWithMoreGuestsThanListedKeepsThemAll() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await fixture.timed("All hands", day: 10, 9)
        let cal = try await fixture.calendar("Work")
        let shown = (0..<100).map { JSONValue.object(["email": .string("g\($0)@example.org")]) }
        await fixture.change { calendar in
            calendar.edits[id] = [
                "calendar": .string(cal), "title": .string("All hands"), "start": .string("2026-11-10T09:00:00[Europe/Stockholm]"),
                "end": .string("2026-11-10T10:00:00[Europe/Stockholm]"), "show_as": .string("busy"),
                "organizer": .object(["email": .string("anna@example.org")]), "attendees": .array(shown),
                "attendees_more": .number(50)
            ]
        }
        let model = await editor(fixture, editing: whole(id))
        #expect(model.people.count == 100)
        #expect(model.morePeople == 50)
        model.details.title = "All hands, moved"
        _ = try await model.save(scope: .event)
        let untouched = try await saved(fixture)
        #expect(untouched["guests"] == nil && untouched["invite"] == nil && untouched["uninvite"] == nil)

        await fixture.change { calendar in
            calendar.edits[id] = [
                "calendar": .string(cal), "title": .string("All hands"), "start": .string("2026-11-10T09:00:00[Europe/Stockholm]"),
                "end": .string("2026-11-10T10:00:00[Europe/Stockholm]"), "show_as": .string("busy"),
                "organizer": .object(["email": .string("anna@example.org")]), "attendees": .array(shown),
                "attendees_more": .number(50)
            ]
        }
        let changing = await editor(fixture, editing: whole(id))
        changing.people.removeAll { $0.email == "g3@example.org" }
        changing.people.append(Address(name: "Ny", email: "ny@example.org"))
        _ = try await changing.save(scope: .event)
        let changed = try await saved(fixture)
        #expect(changed["guests"] == nil)
        #expect(changed["invite"] == "Ny <ny@example.org>")
        #expect(changed["uninvite"] == "g3@example.org")
    }

    /// Every guest taken off an event goes as an empty list of guests.
    @Test func everyGuestTakenOffIsAnEmptyList() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await fixture.timed("Planning", day: 10, 9)
        await fixture.change {
            $0.change(id, [
                "organizer": .object(["email": .string("anna@example.org")]),
                "attendees": .array([.object(["name": .string("Maja Ek"), "email": .string("maja.ek@example.org")])])
            ])
        }
        let model = await editor(fixture, editing: whole(id))
        model.people = []
        _ = try await model.save(scope: .event)
        #expect(try await saved(fixture)["guests"] == "")
    }

    @Test func theInvitedOpenAsPeopleButTheOrganiser() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await fixture.timed("Planning", day: 10, 9)
        await fixture.change {
            $0.change(id, [
                "organizer": .object(["email": .string("anna@example.org")]),
                "attendees": .array([
                    .object(["email": .string("anna@example.org"), "response": .string("accepted")]),
                    .object(["name": .string("Maja Ek"), "email": .string("maja.ek@example.org")])
                ])
            ])
        }
        let model = await editor(fixture, editing: whole(id))
        #expect(model.people.map(\.email) == ["maja.ek@example.org"])
        #expect(!model.hasChanges)
    }

    /// Suggestions come from the people the engine knows, never one already invited.
    @Test func suggestionsAreThePeopleTheEngineKnows() async throws {
        let fixture = try await CalendarFixture.make()
        await fixture.change {
            $0.people = [MailAddress(name: "Maja Ek", email: "maja.ek@example.org"), MailAddress(email: "mats@example.org")]
        }
        let model = await editor(fixture)
        #expect(model.suggestions(for: "ma").map(\.email) == ["maja.ek@example.org", "mats@example.org"])
        model.people = [Address(name: nil, email: "mats@example.org")]
        #expect(model.suggestions(for: "ma").map(\.email) == ["maja.ek@example.org"])
        #expect(model.suggestions(for: "ek").map(\.email) == ["maja.ek@example.org"])
    }

    @Test func aTappedReminderWaitsForTheEditor() throws {
        let app = AppModel()
        app.showNewEvent(day: stockholmTime(day: 12, 0))
        #expect(app.eventEditor?.day == stockholmTime(day: 12, 0))
        let request = EventRequest(event: "e1", occurrence: nil)
        app.showEvent(request)
        #expect(app.eventToShow == nil, "the event being written stays")
        app.eventEditor = nil
        app.openPending()
        #expect(app.eventToShow == request)
    }

    @Test func editingFromDetailsOpensOnceTheyHaveClosed() throws {
        let app = AppModel()
        let request = EventRequest(event: "e1", occurrence: nil)
        app.eventToShow = request
        app.edit(request, scope: .event)
        #expect(app.eventToShow == nil)
        #expect(app.eventEditor == nil, "not while the details are going")
        app.openPending()
        #expect(app.eventEditor?.editing == request)
    }

    /// A new event is never offered a calendar of an account this build cannot sync.
    @Test func anUnavailableAccountsCalendarsAreNotOffered() async throws {
        let world = try await MailWorld.make { mail in
            let home = await mail.addAccount("home@example.org")
            let anna = await mail.addAccount("anna@example.org")
            await mail.changeAccounts { $0.change(home) { $0.provider = "gone" } }
            await mail.changeCalendar { calendar in
                calendar.addCalendar("Family", account: home)
                calendar.addCalendar("Work", account: anna)
            }
        }
        let model = EventEditorModel(app: world.app, editing: nil, day: nil, calendar: phoneCalendar())
        await model.load()
        #expect(model.writableCalendars.map(\.account.email) == ["anna@example.org"])
    }

    @Test func aCustomRuleACalendarCantHoldBlocksSaving() async throws {
        let fixture = try await CalendarFixture.make()
        let family = try await fixture.calendar("Family")
        let hourly = RecurrenceRule(freq: .hourly, interval: 4, count: 3)
        await fixture.change { $0.unholdable[family] = [hourly] }
        let id = try await series(fixture, day: 10, rule: hourly)
        let model = await editor(fixture, editing: whole(id))
        #expect(!model.isOverLimits && model.canSave)
        model.calendar = family
        await model.checkRule()
        #expect(model.isOverLimits && !model.canSave)
        let check = try #require(await fixture.world.commands("calendar.rule_check").last?.params)
        #expect(check["calendar"] == family && check["start"] == "2026-11-10T09:00:00[Europe/Stockholm]")
        #expect(FakeCalendar.rule(check["rule_parts"]) == hourly)
        model.repeatChoice = .weekly
        await model.checkRule()
        #expect(!model.isOverLimits && model.canSave)
    }

    @Test func aWeeklySeriesMovedToAnotherDayRepeatsOnIt() async throws {
        let fixture = try await CalendarFixture.make()
        // Tuesdays, from Tuesday 10 November.
        let id = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .weekly, byDay: days(2)))
        let model = await editor(fixture, editing: whole(id))
        #expect(model.repeatChoice == .weekly)
        model.start = fixture.at(day: 11, 9)
        #expect(model.repeatChoice == .weekly, "still every week, now on Wednesdays")
        _ = try await model.save(scope: .event)
        let sent = try await saved(fixture)
        // Every week from Wednesday the 11th: on Wednesdays, the Tuesday no longer named.
        #expect(FakeCalendar.rule(sent["rule_parts"]) == RecurrenceRule(freq: .weekly))
        #expect(sent["start"] == "2026-11-11T09:00:00[Europe/Stockholm]")
    }

    @Test func aMonthlySeriesMovedToAnotherDateRepeatsOnIt() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .monthly, byMonthDay: [10]))
        let model = await editor(fixture, editing: whole(id))
        model.start = fixture.at(day: 12, 9)
        #expect(model.repeatChoice == .monthly)
        _ = try await model.save(scope: .event)
        let sent = try await saved(fixture)
        #expect(FakeCalendar.rule(sent["rule_parts"]) == RecurrenceRule(freq: .monthly))
        #expect(sent["start"] == "2026-11-12T09:00:00[Europe/Stockholm]")
    }

    /// A rule the picker does not show (another set of weekdays, seconds, a calendar scale, a skip,
    /// unknown parts, a frequency under a day) is Custom, and moving the series sends it as it came.
    @Test func aRuleThePickerDoesNotShowIsKeptOnAMove() async throws {
        let rules = [
            RecurrenceRule(freq: .weekly, byDay: days(2, 4)), RecurrenceRule(freq: .weekly, byDay: days(2), bySecond: [30]),
            RecurrenceRule(freq: .monthly, byMonthDay: [10], rscale: "GREGORIAN"),
            RecurrenceRule(freq: .monthly, rscale: "GREGORIAN", skip: .backward),
            RecurrenceRule(freq: .weekly, otherParts: ["X-OWN=kept"]), RecurrenceRule(freq: .hourly, interval: 4, count: 3)
        ]
        for rule in rules {
            let fixture = try await CalendarFixture.make()
            let id = try await series(fixture, day: 10, rule: rule)
            let model = await editor(fixture, editing: whole(id))
            #expect(model.repeatChoice == .custom, "\(rule)")
            model.start = fixture.at(day: 12, 9)
            #expect(model.repeatChoice == .custom, "\(rule)")
            _ = try await model.save(scope: .event)
            #expect(try await savedRule(fixture) == rule)
        }
    }

    @Test func aRuleWithAnotherWeekStartIsCustom() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .weekly, weekStart: 7))
        #expect(await editor(fixture, editing: whole(id)).repeatChoice == .custom)
    }

    @Test func lateInTheEveningANewEventStartsAtMidnight() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture, now: { fixture.at(day: 10, 23, 40) })
        #expect(model.start == fixture.at(day: 11, 0))
        #expect(model.end == fixture.at(day: 11, 0, 30))
    }

    @Test func aNewZoneKeepsTheHoursShown() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture, start: fixture.at(day: 10, 11))
        model.zone = try #require(TimeZone(identifier: "America/New_York"))
        #expect(model.details.start
            == .zoned(DateComponents(year: 2026, month: 11, day: 10, hour: 11, minute: 0, second: 0), zone: "America/New_York"))
        #expect(model.start == fixture.at(day: 10, 17), "11 in New York is 17 in Stockholm")
        _ = try await model.save(scope: .event)
        #expect(try await saved(fixture)["start"] == "2026-11-10T11:00:00[America/New_York]")
    }

    /// An event in a zone only its calendar object defines, which no IANA zone matches, opens as UTC
    /// times with no zone: shown at its instant on the phone, saved back as UTC for the engine to put
    /// into the event's own zone.
    @Test func anEventTheEngineOpensInUTCSavesInUTC() async throws {
        let fixture = try await CalendarFixture.make()
        let cal = try await fixture.calendar("Work")
        let instant = Date(timeIntervalSince1970: 1_795_146_180)  // 2026-11-20T03:43:00Z
        let id = await fixture.change { calendar in
            let id = calendar.addEvent("Odd zone", calendar: cal, start: instant)
            calendar.edits[id] = [
                "calendar": .string(cal), "title": .string("Odd zone"), "start": .string("2026-11-20T03:43:00Z"),
                "end": .string("2026-11-20T04:43:00Z"), "show_as": .string("busy")
            ]
            return id
        }
        let model = await editor(fixture, editing: whole(id))
        #expect(model.start == instant && model.end == instant.addingTimeInterval(3_600))
        _ = try await model.save(scope: .event)
        var sent = try await saved(fixture)
        #expect(sent["start"] == "2026-11-20T03:43:00Z" && sent["end"] == "2026-11-20T04:43:00Z")
        let moved = await editor(fixture, editing: whole(id))
        moved.start = instant.addingTimeInterval(3_600)
        _ = try await moved.save(scope: .event)
        sent = try await saved(fixture)
        #expect(sent["start"] == "2026-11-20T04:43:00Z" && sent["end"] == "2026-11-20T05:43:00Z")
    }

    @Test func aTimedEventOverSeveralDaysBecomesThoseDays() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        model.start = fixture.at(day: 10, 22)
        model.end = fixture.at(day: 12, 1)
        model.isAllDay = true
        #expect(model.details.start == .date(year: 2026, month: 11, day: 10))
        #expect(model.details.end == .date(year: 2026, month: 11, day: 13))
        #expect(model.end == stockholmTime(day: 12, 0), "the last day shown is the 12th")
    }

    // MARK: Show as, private, length and repeat

    @Test func showAsAndPrivateAreSaved() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        model.details.title = "Dentist"
        #expect(model.details.showAs == .busy && !model.details.isPrivate)
        model.details.showAs = .away
        model.details.isPrivate = true
        _ = try await model.save(scope: .event)
        let sent = try await saved(fixture)
        #expect(sent["show_as"] == "away" && sent["private"] == "yes")
    }

    @Test func theLengthMovesTheEnd() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        #expect(model.durationMinutes == EventEditorModel.defaultMinutes)
        model.durationMinutes = 90
        #expect(model.end.timeIntervalSince(model.start) == 90 * 60)
        model.start = model.start.addingTimeInterval(3_600)
        #expect(model.durationMinutes == 90, "moving the start keeps the length")
    }

    @Test func weekdayPresetIsMOtoFR() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        model.repeatChoice = .weekdays
        let rule = try #require(model.rule)
        #expect(rule.freq == .weekly && rule.interval == 1)
        #expect(rule.byDay.map(\.weekday) == [1, 2, 3, 4, 5] && rule.byDay.allSatisfy { $0.ordinal == 0 })
        #expect(model.repeatChoice == .weekdays)
        _ = try await model.save(scope: .event)
        #expect(try await savedRule(fixture) == RecurrenceRule(freq: .weekly, byDay: days(1, 2, 3, 4, 5)))
    }

    /// A weekly repeat on days that do not hold the start moves the start to the first that does,
    /// keeping its clock and length, as Outlook lays out the series: no extra first occurrence.
    @Test func aWeeklyRepeatMovesTheStartToItsFirstDay() async throws {
        let fixture = try await CalendarFixture.make()
        let friday = await editor(fixture, start: stockholmTime(day: 13, 10))
        let length = friday.end.timeIntervalSince(friday.start)
        var tuesday = try #require(friday.customRepeat)
        tuesday.frequency = .weekly
        tuesday.weekdays = [2]
        friday.customRepeat = tuesday
        #expect(friday.start == stockholmTime(day: 17, 10))
        #expect(friday.end.timeIntervalSince(friday.start) == length)
        #expect(friday.rule?.byDay.map(\.weekday) == [2])

        let saturday = await editor(fixture, start: stockholmTime(day: 14, 9))
        saturday.repeatChoice = .weekdays
        #expect(saturday.start == stockholmTime(day: 16, 9))

        let both = await editor(fixture, start: stockholmTime(day: 13, 10))
        var fridayAndTuesday = try #require(both.customRepeat)
        fridayAndTuesday.frequency = .weekly
        fridayAndTuesday.weekdays = [2, 5]
        both.customRepeat = fridayAndTuesday
        #expect(both.start == stockholmTime(day: 13, 10))

        // Days changed again count from the start the owner chose, not the one moved for them.
        let toggled = await editor(fixture, start: stockholmTime(day: 13, 10))
        var pattern = try #require(toggled.customRepeat)
        pattern.frequency = .weekly
        pattern.weekdays = [2]
        toggled.customRepeat = pattern
        pattern.weekdays = [1]
        toggled.customRepeat = pattern
        #expect(toggled.start == stockholmTime(day: 16, 10))
        toggled.repeatChoice = .daily
        #expect(toggled.start == stockholmTime(day: 13, 10))
    }

    @Test func untilRuleIsEditable() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await series(fixture, day: 10, rule: RecurrenceRule(
            freq: .weekly, until: .utc(Cal.instant(2026, 11, 30, 22, 59, in: .gmt)), byDay: days(2)))
        let model = await editor(fixture, editing: whole(id))
        var custom = try #require(model.customRepeat)
        #expect(custom.frequency == .weekly && custom.interval == 1 && custom.weekdays == [2])
        guard case let .onDay(day) = custom.end else {
            Issue.record("an UNTIL rule ends on its date")
            return
        }
        #expect(phoneCalendar().isDate(day, inSameDayAs: fixture.at(day: 30, 12)))
        custom.end = .after(5)
        custom.interval = 2
        custom.weekdays = [2, 4]
        model.customRepeat = custom
        _ = try await model.save(scope: .event)
        #expect(try await savedRule(fixture) == RecurrenceRule(freq: .weekly, interval: 2, count: 5, byDay: days(2, 4)))
    }

    @Test func aCustomEndOnADateEndsThatDay() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        var custom = try #require(model.customRepeat)
        custom.frequency = .daily
        custom.end = .onDay(stockholmTime(day: 12, 0))
        model.customRepeat = custom
        _ = try await model.save(scope: .event)
        let rule = try #require(try await savedRule(fixture))
        #expect(rule.freq == .daily)
        let until = try #require(rule.until.flatMap { EventTime($0).instant(in: stockholm) })
        #expect(phoneCalendar().isDate(until, inSameDayAs: fixture.at(day: 12, 12)))
    }

    @Test func monthlyByWeekdayIsTheStartsWeekdayOfTheMonth() async throws {
        let fixture = try await CalendarFixture.make()
        // Tuesday 10 November is the second Tuesday.
        let id = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .monthly))
        let model = await editor(fixture, editing: whole(id))
        var custom = try #require(model.customRepeat)
        #expect(custom.frequency == .monthly && custom.monthlyBy == .date)
        custom.monthlyBy = .weekday
        model.customRepeat = custom
        _ = try await model.save(scope: .event)
        #expect(try await savedRule(fixture) == RecurrenceRule(freq: .monthly, byDay: [WeekdayNum(weekday: 2, ordinal: 2)]))
    }

    @Test func aRuleTheCustomScreenCantShowIsNotOpenedInIt() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await series(fixture, day: 10, rule: RecurrenceRule(freq: .hourly, interval: 4, count: 3))
        #expect(await editor(fixture, editing: whole(id)).customRepeat == nil)
    }

    @Test func openingCustomAndBackingOutLeavesTheEventNotRepeating() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        // The custom screen opens on its pattern; nothing is changed on it.
        #expect(model.openCustom()?.frequency == .weekly)
        #expect(model.rule == nil && model.repeatChoice == .never)
        _ = try await model.save(scope: .event)
        #expect(try await saved(fixture)["rule"] == nil)
        #expect(try await saved(fixture)["rule_parts"] == nil)
    }

    @Test func aCustomPatternFollowsTheStart() async throws {
        let fixture = try await CalendarFixture.make()
        // Tuesday 10 November is the second Tuesday.
        let id = try await series(fixture, day: 10, rule: RecurrenceRule(
            freq: .monthly, count: 6, byDay: [WeekdayNum(weekday: 2, ordinal: 2)]))
        let model = await editor(fixture, editing: whole(id))
        #expect(model.repeatChoice == .custom)
        // Wednesday 18 November is the third Wednesday.
        model.start = fixture.at(day: 18, 9)
        #expect(model.customRepeat?.monthlyBy == .weekday)
        _ = try await model.save(scope: .event)
        #expect(try await savedRule(fixture)
            == RecurrenceRule(freq: .monthly, count: 6, byDay: [WeekdayNum(weekday: 3, ordinal: 3)]))
    }

    @Test func aLengthOutOfRangeIsClampedNotATrap() {
        #expect(EventEditorModel.lengthMinutes(.infinity) == EventEditorModel.maxMinutes)
        #expect(EventEditorModel.lengthMinutes(-.infinity) == 0)
        #expect(EventEditorModel.lengthMinutes(.nan) == 0)
        #expect(EventEditorModel.lengthMinutes(1e300) == EventEditorModel.maxMinutes)
        #expect(EventEditorModel.lengthMinutes(-300) == 0)
        #expect(EventEditorModel.lengthMinutes(5_400) == 90)
    }

    @Test func aHugeEventStillHasALength() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await editor(fixture)
        // Further than the calendar reads: no trap, and a length within the bounds.
        model.details.end = .utc(Date(timeIntervalSinceReferenceDate: 1e300))
        #expect((0...EventEditorModel.maxMinutes).contains(model.durationMinutes))
    }
}
