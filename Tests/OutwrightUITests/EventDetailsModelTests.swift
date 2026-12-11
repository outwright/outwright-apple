// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// The event's details on the engine: what the sheet shows of `calendar.event`, and the commands its
/// buttons run. What the owner may do (answer, keep the reply back, remove) and how a conflict is
/// held are the engine's (its tests); the sheet shows what it is told.
@MainActor @Suite struct EventDetailsModelTests {
    private func details(_ fixture: CalendarFixture, _ id: String, occurrence: String? = nil) async -> EventDetailsModel {
        let model = EventDetailsModel(
            app: fixture.app, request: EventRequest(event: id, occurrence: occurrence), calendar: phoneCalendar(),
            defaults: freshDefaults())
        await model.reload()
        return model
    }

    /// A reminder's tap at a cold launch opens the details before the engine answers: they wait for
    /// it rather than say the event is not there.
    @Test func detailsOpenedBeforeTheEngineAnsweredWaitForIt() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await fixture.timed("Planning", day: 10, 9)
        let early = AppModel(client: fixture.app.client, host: FakeEngineHost())
        let waiting = EventDetailsModel(
            app: early, request: EventRequest(event: id, occurrence: nil), calendar: phoneCalendar(),
            defaults: freshDefaults())
        await waiting.reload()
        #expect(!waiting.loaded && !waiting.failed)
        let model = await details(fixture, id)
        #expect(model.loaded && model.event?.title == "Planning")
    }

    /// Email attendees reaches every guest, those beyond the 50 the details carry too.
    @Test func emailAttendeesReachesEveryGuest() async throws {
        let fixture = try await CalendarFixture.make()
        let cal = try await fixture.calendar("Work")
        let all = (0..<80).map { JSONValue.object(["email": .string("g\($0)@example.org")]) }
        let start = fixture.at(day: 10, 9)
        var id = ""
        id = await fixture.change {
            $0.addEvent("All hands", calendar: cal, start: start, extra: [
                "organizer": .object(["email": .string("anna@example.org")]), "attendees": .array(all)
            ])
        }
        let model = await details(fixture, id)
        #expect(model.attendees.count == 50)
        #expect(model.moreAttendees == 30)
        let everyone = await model.everyoneToEmail()
        #expect(everyone.count == 80)
        #expect(await fixture.world.commands("calendar.event").last?.params["attendees"] == "all")
    }

    private func meeting(_ fixture: CalendarFixture, extra: [String: JSONValue] = [:]) async throws -> String {
        var fields: [String: JSONValue] = [
            "organizer": .object(["email": .string("anna@example.org")]),
            "attendees": .array([
                .object(["name": .string("Anna"), "email": .string("anna@example.org"), "response": .string("accepted")]),
                .object(["name": .string("Maja Ek"), "email": .string("maja.ek@example.org"), "response": .string("declined")]),
                .object(["email": .string("johan.berg@example.org"), "response": .string("tentative")]),
                .object(["email": .string("nils@example.org"), "response": .string("needsAction")])
            ])
        ]
        for (key, value) in extra { fields[key] = value }
        let cal = try await fixture.calendar("Work")
        let start = fixture.at(day: 10, 9)
        let given = fields
        var id = ""
        id = await fixture.change { $0.addEvent("Planning", calendar: cal, start: start, extra: given) }
        return id
    }

    /// An invitation from Maja to Anna on November 10, 09:00, as the engine reads it.
    private func invitation(_ fixture: CalendarFixture, extra: [String: JSONValue] = [:]) async throws -> String {
        var fields: [String: JSONValue] = [
            "invitation": .bool(true), "editable": .bool(false), "response": .string("needsAction"),
            "reminder": .number(15), "can_answer": .bool(true),
            "organizer": .object(["email": .string("maja.ek@example.org")]),
            "attendees": .array([
                .object(["email": .string("maja.ek@example.org"), "response": .string("accepted")]),
                .object(["email": .string("anna@example.org"), "response": .string("needsAction")])
            ])
        ]
        for (key, value) in extra { fields[key] = value }
        let cal = try await fixture.calendar("Work")
        let start = fixture.at(day: 10, 9)
        let given = fields
        var id = ""
        id = await fixture.change { $0.addEvent("Invited", calendar: cal, start: start, extra: given) }
        return id
    }

    @Test func theZoneNoteComesFromTheEnginesZone() async throws {
        let fixture = try await CalendarFixture.make()
        let call = try await fixture.timed("Call", day: 10, 15)
        await fixture.change {
            $0.change(call, ["zone": .string("America/New_York"), "zone_offset": .number(-5 * 3_600)])
        }
        #expect(await details(fixture, call).zoneNote != nil)
        let here = try await fixture.timed("Here", day: 10, 9)
        await fixture.change { $0.change(here, ["zone": .string("Europe/Stockholm"), "zone_offset": .number(3_600)]) }
        #expect(await details(fixture, here).zoneNote == nil)
        #expect(await details(fixture, try await fixture.timed("UTC", day: 10, 9)).zoneNote == nil)
    }

    @Test func anInvitationIsAnsweredNotEdited() async throws {
        let fixture = try await CalendarFixture.make()
        let invited = await details(fixture, try await invitation(fixture))
        #expect(!invited.canEdit && invited.isInvitation && invited.canAnswer)
        let own = await details(fixture, try await meeting(fixture))
        #expect(own.canEdit && !own.isInvitation && !own.canAnswer)
        #expect(!own.canEditReminder)
    }

    @Test func attendeesShowResponses() async throws {
        let fixture = try await CalendarFixture.make()
        let model = await details(fixture, try await meeting(fixture))
        #expect(model.organizer == "Anna")
        #expect(model.attendees.map(\.email) == ["maja.ek@example.org", "johan.berg@example.org", "nils@example.org"])
        #expect(model.attendees.map(\.response) == ["declined", "tentative", "needsAction"])
    }

    @Test func emailAttendeesWritesToEveryoneButTheOwner() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await meeting(fixture, extra: ["organizer": .object(["email": .string("johan.berg@example.org")])])
        let model = await details(fixture, id)
        #expect(model.emailPeople.map(\.email) == ["johan.berg@example.org", "maja.ek@example.org", "nils@example.org"])
    }

    /// The owner's extra addresses are the owner's: Email attendees leaves them out too.
    @Test func emailAttendeesLeavesOutTheOwnersExtraAddresses() async throws {
        let fixture = try await CalendarFixture.make()
        await fixture.world.mail.changeAccounts { [anna = fixture.anna] in $0.change(anna) { $0.senders = ["info@example.org"] } }
        await fixture.app.reloadEngineAccounts()
        let id = try await meeting(fixture, extra: [
            "organizer": .object(["email": .string("johan.berg@example.org")]),
            "attendees": .array([
                .object(["email": .string("INFO@example.org"), "response": .string("accepted")]),
                .object(["email": .string("nils@example.org"), "response": .string("needsAction")])
            ])
        ])
        let model = await details(fixture, id)
        #expect(model.emailPeople.map(\.email) == ["johan.berg@example.org", "nils@example.org"])
    }

    @Test func theMeetingLinkStandsApartFromOtherLinks() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await meeting(fixture, extra: [
            "place": .string("Room 4, https://meet.example.org/abc"),
            "notes": .string("Agenda: https://example.org/agenda\nJoin: https://teams.microsoft.com/l/meetup-join/19%3aabc/0 javascript:alert(1)")
        ])
        let model = await details(fixture, id)
        #expect(model.meeting?.host() == "teams.microsoft.com")
        #expect(model.otherLinks.map(\.absoluteString) == ["https://meet.example.org/abc", "https://example.org/agenda"])
    }

    /// Join shows with the title, never after it: the details do not wait for the calendars' read.
    @Test func joinShowsWithTheTitle() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await meeting(fixture, extra: ["notes": .string("https://teams.microsoft.com/l/meetup-join/19%3aabc/0")])
        let model = EventDetailsModel(
            app: fixture.app, request: EventRequest(event: id, occurrence: nil), calendar: phoneCalendar(),
            defaults: freshDefaults())
        await fixture.world.mail.hold("calendar.list")
        let reading = Task { await model.reload() }
        try await fixture.world.until { await MainActor.run { model.event != nil } }
        #expect(model.event != nil)
        #expect(model.meeting?.host() == "teams.microsoft.com")
        // The calendars' read was asked, and is still unanswered.
        try await fixture.world.mail.whenHeld("calendar.list")
        await fixture.world.mail.release("calendar.list")
        await reading.value
    }

    /// A tapped reminder names its event as the engine's reminders carry it: the event's id, and
    /// for an occurrence of a series the token `calendar.events` gives it.
    @Test func notificationOpensItsEvent() throws {
        let info: [AnyHashable: Any] = ["account": "a1", "calendar": "k3", "event": "e42", "occurrence": "20261110"]
        let request = try #require(EventRequest(userInfo: info))
        #expect(request.event == "e42")
        #expect(request.occurrence == "20261110")
        #expect(EventRequest(userInfo: ["event": "e7", "occurrence": "20261110T080000Z"])?.occurrence == "20261110T080000Z")
        #expect(EventRequest(userInfo: ["event": "e7"])?.occurrence == nil)
        #expect(EventRequest(userInfo: ["event": Int64(7)]) == nil)
        #expect(EventRequest(userInfo: ["event": ""]) == nil)
        #expect(EventRequest(userInfo: ["s": "subscription"]) == nil)
        #expect(EventRequest(userInfo: ["event": "e7", "occurrence": "not a token"])?.occurrence == nil)
    }

    /// A read that fails keeps what was shown under the banner; an event the calendar no longer has
    /// is gone, which is no failure.
    @Test func aReadErrorIsNotAMissingEvent() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await fixture.timed("Planning", day: 10, 9)
        let model = await details(fixture, id)
        await fixture.change { $0.failing["calendar.event"] = "server_failed" }
        await model.reload()
        #expect(model.failed)
        #expect(model.event != nil)
        await fixture.change { $0.failing["calendar.event"] = nil }
        await fixture.change { $0.events.removeAll { $0["id"]?.string == id } }
        await model.reload()
        #expect(!model.failed)
        #expect(model.event == nil && model.loaded)
    }

    /// An edit saved while its server write waits shows as the engine holds it now, the owner's
    /// version, and a change the server refused offers Discard.
    @Test func testPendingEventShowsPending() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await fixture.timed("Planning", day: 10, 9)
        let editor = EventEditorModel(
            app: fixture.app, editing: EventRequest(event: id, occurrence: nil), day: nil, calendar: phoneCalendar())
        await editor.load()
        editor.details.title = "Planning moved"
        _ = try await editor.save(scope: .event)
        // The change waits for the server, and the details show it as the owner made it.
        #expect(try await fixture.app.client.pendingEventChanges(account: fixture.anna) == 1)
        let model = await details(fixture, id)
        #expect(model.event?.title == "Planning moved")
        let calendar = await fixture.model()
        #expect(calendar.days.first?.timed.map(\.event.title) == ["Planning moved"])
        await fixture.change { $0.change(id, ["change_failed": .bool(true)]) }
        await model.reload()
        #expect(model.changeFailed)
        try await model.discardFailedChange()
        #expect(await fixture.world.commands("calendar.discard_failed").map(\.params) == [["id": id]])
        #expect(!model.changeFailed)
    }

    @Test func deletingOneOccurrenceNamesIt() async throws {
        let fixture = try await CalendarFixture.make()
        let cal = try await fixture.calendar("Work")
        var id = ""
        let start = fixture.at(day: 11, 9)
        id = await fixture.change {
            $0.addEvent("Stand-up", calendar: cal, start: start, extra: [
                "series": .bool(true), "occurrence": .string("20261111T080000Z")
            ])
        }
        let model = await details(fixture, id, occurrence: "20261111T080000Z")
        #expect(model.isSeries)
        try await model.delete(scope: try #require(model.occurrenceScope))
        #expect(await fixture.world.commands("calendar.delete").map(\.params)
            == [["id": id, "occurrence": "20261111T080000Z"]])
        #expect(model.event == nil)
    }

    /// Deleting a meeting with guests cancels it: they are told.
    @Test func deletingAMeetingCancelsIt() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await meeting(fixture)
        let model = await details(fixture, id)
        try await model.delete(scope: .event)
        #expect(await fixture.world.commands("calendar.cancel_meeting").map(\.params) == [["id": id]])
        #expect(model.event == nil)
    }

    @Test func testConflictResolve() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await fixture.timed("Theirs", day: 10, 9)
        await fixture.change { $0.change(id, ["conflict": .number(2)]) }
        let model = await details(fixture, id)
        #expect(model.conflictChanges == 2)
        try await model.applyAgain()
        #expect(await fixture.world.commands("calendar.resolve").map(\.params) == [["id": id, "keep": "mine"]])
        #expect(model.conflictChanges == 0)

        // Applying again where it tells people is the meeting's resolve.
        await fixture.change { $0.change(id, ["conflict": .number(1), "tells": .number(3)]) }
        await model.reload()
        try await model.applyAgain()
        #expect(await fixture.world.commands("calendar.resolve_meeting").map(\.params) == [["id": id]])
        #expect(model.conflictChanges == 0)

        await fixture.change { $0.change(id, ["conflict": .number(1), "tells": .number(0)]) }
        await model.reload()
        try await model.discard()
        #expect(await fixture.world.commands("calendar.resolve").last?.params == ["id": id, "keep": "theirs"])
        #expect(model.conflictChanges == 0)
    }

    @Test func testRespondToInvitation() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await invitation(fixture)
        let model = await details(fixture, id)
        #expect(model.response == .needsAction)
        // Where the reply can't be kept back, it goes whatever was chosen, with its comment.
        #expect(!model.canWithholdReply)
        try await model.answer(.tentative, sendReply: false, scope: .event, comment: "Late")
        #expect(await fixture.world.commands("calendar.respond").last?.params
            == ["id": id, "answer": "tentative", "send": "yes", "comment": "Late"])
        #expect(model.response == .tentative)
        // Where it can, the owner's choice holds, and no comment goes without the reply.
        await fixture.change { $0.change(id, ["can_withhold_reply": .bool(true)]) }
        await model.reload()
        try await model.answer(.accepted, sendReply: false, scope: .occurrence("20261110T080000Z"), comment: "Hi")
        #expect(await fixture.world.commands("calendar.respond").last?.params
            == ["id": id, "answer": "accept", "send": "no", "occurrence": "20261110T080000Z"])
        #expect(model.canEditReminder)
        try await model.setReminder(60, scope: .event)
        #expect(await fixture.world.commands("calendar.reminder").last?.params == ["id": id, "minutes": "60"])
        #expect(model.event?.reminder == 60)
        try await model.setReminder(nil, scope: .event)
        #expect(await fixture.world.commands("calendar.reminder").last?.params == ["id": id])
    }

    @Test func deleteOnInvitationDeclines() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await invitation(fixture)
        let model = await details(fixture, id)
        #expect(model.canDecline)
        try await model.declineByDeleting(scope: .event)
        #expect(await fixture.world.commands("calendar.respond").last?.params
            == ["id": id, "answer": "decline", "remove": "yes"])
        #expect(model.event == nil)
    }

    @Test func cancelledEventOffersRemove() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await invitation(fixture, extra: [
            "status": .string("cancelled"), "can_answer": .bool(false), "can_remove": .bool(true)
        ])
        let model = await details(fixture, id)
        #expect(model.canRemoveCancelled)
        #expect(!model.canAnswer)
        try await model.removeFromCalendar()
        #expect(await fixture.world.commands("calendar.remove_cancelled").map(\.params) == [["id": id]])
        #expect(model.event == nil)
    }

    @Test func aFailedReplyIsRetriedFromTheDetails() async throws {
        let fixture = try await CalendarFixture.make()
        let id = try await invitation(fixture, extra: ["reply_failed": .bool(true)])
        let model = await details(fixture, id)
        #expect(model.replyFailed)
        await fixture.change { $0.failing["calendar.retry_reply"] = "no_folder" }
        await #expect(throws: InvitationError.noDraftsFolder) { try await model.retryReply() }
        await fixture.change { $0.failing["calendar.retry_reply"] = nil }
        try await model.retryReply()
        #expect(!model.replyFailed)
    }
}
