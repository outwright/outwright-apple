// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// An event as the owner meets it on its details: their own meeting and its guests, an invitation
/// answered, a time proposed and a guest's proposal taken, forwarded, removed, cancelled, a conflict
/// settled and an edit waiting for the server. What the owner may do is the engine's; the details
/// show what they are told.
@MainActor @Suite struct EventDetailsScenarioTests {
    private func details(_ fixture: CalendarFixture, _ id: String, occurrence: String? = nil) async -> EventDetailsModel {
        let model = EventDetailsModel(
            app: fixture.app, request: EventRequest(event: id, occurrence: occurrence), calendar: phoneCalendar(),
            defaults: freshDefaults())
        await model.reload()
        return model
    }

    private func add(_ fixture: CalendarFixture, _ title: String, _ fields: [String: JSONValue]) async throws -> String {
        let cal = try await fixture.calendar("Work")
        let start = fixture.at(day: 10, 9)
        var id = ""
        id = await fixture.change { $0.addEvent(title, calendar: cal, start: start, extra: fields) }
        return id
    }

    private static func person(_ email: String, _ response: String, name: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["email": .string(email), "response": .string(response)]
        if let name { fields["name"] = .string(name) }
        return .object(fields)
    }

    /// The owner's own meeting with four guests.
    private func meeting(_ fixture: CalendarFixture, extra: [String: JSONValue] = [:]) async throws -> String {
        var fields: [String: JSONValue] = [
            "organizer": .object(["email": .string("anna@example.org")]),
            "attendees": .array([
                Self.person("anna@example.org", "accepted", name: "Anna"),
                Self.person("maja.ek@example.org", "declined", name: "Maja Ek"),
                Self.person("johan.berg@example.org", "tentative"),
                Self.person("nils@example.org", "needsAction")
            ])
        ]
        for (key, value) in extra { fields[key] = value }
        return try await add(fixture, "Planning", fields)
    }

    /// An invitation from Maja to Anna.
    private func invitation(_ fixture: CalendarFixture, extra: [String: JSONValue] = [:]) async throws -> String {
        var fields: [String: JSONValue] = [
            "invitation": .bool(true), "editable": .bool(false), "response": .string("needsAction"),
            "reminder": .number(15), "can_answer": .bool(true),
            "organizer": .object(["email": .string("maja.ek@example.org")]),
            "attendees": .array([
                Self.person("maja.ek@example.org", "accepted"), Self.person("anna@example.org", "needsAction")
            ])
        ]
        for (key, value) in extra { fields[key] = value }
        return try await add(fixture, "Invited", fields)
    }

    @Test(.scenario) func anEventOnItsDetails() async throws {
        let fixture = try await CalendarFixture.make()
        defer { fixture.world.close() }

        try await step("details opened before the engine answered wait for it") {
            let id = try await fixture.timed("Early", day: 10, 9)
            let early = AppModel(client: fixture.app.client, host: FakeEngineHost())
            let waiting = EventDetailsModel(
                app: early, request: EventRequest(event: id, occurrence: nil), calendar: phoneCalendar(),
                defaults: freshDefaults())
            await waiting.reload()
            #expect(!waiting.loaded && !waiting.failed)
            let model = await details(fixture, id)
            #expect(model.loaded && model.event?.title == "Early")
        }
        try await step("a reminder's tap names its event, and what is no event is none") {
            let info: [AnyHashable: Any] = ["account": "a1", "calendar": "k3", "event": "e42", "occurrence": "20261110"]
            let request = try #require(EventRequest(userInfo: info))
            #expect(request.event == "e42" && request.occurrence == "20261110")
            #expect(EventRequest(userInfo: ["event": "e7"])?.occurrence == nil)
            #expect(EventRequest(userInfo: ["event": Int64(7)]) == nil)
            #expect(EventRequest(userInfo: ["event": ""]) == nil)
            #expect(EventRequest(userInfo: ["event": "e7", "occurrence": "not a token"])?.occurrence == nil)
        }

        let planning = try await meeting(fixture, extra: [
            "place": .string("Room 4, https://meet.example.org/abc"),
            "notes": .string("Agenda: https://example.org/agenda\nJoin: https://teams.microsoft.com/l/meetup-join/19%3aabc/0 javascript:alert(1)")
        ])
        try await step("the owner's meeting: guests with their answers, edited and not answered, the others written to") {
            let model = await details(fixture, planning)
            #expect(model.organizer == "Anna")
            #expect(model.attendees.map(\.email) == ["maja.ek@example.org", "johan.berg@example.org", "nils@example.org"])
            #expect(model.attendees.map(\.response) == ["declined", "tentative", "needsAction"])
            #expect(model.canEdit && !model.isInvitation && !model.canAnswer && !model.canEditReminder)
            #expect(model.emailPeople.map(\.email) == ["maja.ek@example.org", "johan.berg@example.org", "nils@example.org"])
        }
        try await step("the meeting link stands apart from the other links") {
            let model = await details(fixture, planning)
            #expect(model.meeting?.host() == "teams.microsoft.com")
            #expect(model.otherLinks.map(\.absoluteString) == ["https://meet.example.org/abc", "https://example.org/agenda"])
        }
        try await step("Email attendees leaves out the owner's extra addresses too") {
            await fixture.world.mail.changeAccounts { [anna = fixture.anna] in $0.change(anna) { $0.senders = ["info@example.org"] } }
            await fixture.app.reloadEngineAccounts()
            let id = try await meeting(fixture, extra: [
                "organizer": .object(["email": .string("johan.berg@example.org")]),
                "attendees": .array([Self.person("INFO@example.org", "accepted"), Self.person("nils@example.org", "needsAction")])
            ])
            #expect(await details(fixture, id).emailPeople.map(\.email) == ["johan.berg@example.org", "nils@example.org"])
        }
        try await step("a meeting with more guests than the details carry says how many more, and Email reaches them all") {
            let all = (0..<80).map { JSONValue.object(["email": .string("g\($0)@example.org")]) }
            let id = try await add(fixture, "All hands", [
                "organizer": .object(["email": .string("anna@example.org")]), "attendees": .array(all)
            ])
            let model = await details(fixture, id)
            #expect(model.attendees.count == 50 && model.moreAttendees == 30)
            #expect(await model.everyoneToEmail().count == 80)
            #expect(await fixture.world.commands("calendar.event").last?.params["attendees"] == "all")
        }
        try await step("the zone note comes from the engine's zone and is left out where the zone is the phone's") {
            let call = try await fixture.timed("Call", day: 10, 15)
            await fixture.change { $0.change(call, ["zone": .string("America/New_York"), "zone_offset": .number(-5 * 3_600)]) }
            #expect(await details(fixture, call).zoneNote != nil)
            let here = try await fixture.timed("Here", day: 10, 9)
            await fixture.change { $0.change(here, ["zone": .string("Europe/Stockholm"), "zone_offset": .number(3_600)]) }
            #expect(await details(fixture, here).zoneNote == nil)
            #expect(await details(fixture, try await fixture.timed("UTC", day: 10, 9)).zoneNote == nil)
        }
        try await step("Join shows with the title, before the calendars' read is answered") {
            let id = try await meeting(fixture, extra: ["notes": .string("https://teams.microsoft.com/l/meetup-join/19%3aabc/0")])
            let model = EventDetailsModel(
                app: fixture.app, request: EventRequest(event: id, occurrence: nil), calendar: phoneCalendar(),
                defaults: freshDefaults())
            await fixture.world.mail.hold("calendar.list")
            let reading = Task { await model.reload() }
            try await waitUntil("the event shown") { model.event != nil }
            #expect(model.meeting?.host() == "teams.microsoft.com")
            try await fixture.world.mail.whenHeld("calendar.list")
            await fixture.world.mail.release("calendar.list")
            _ = try await finished(reading)
        }
        try await step("a read that fails keeps what was shown under the banner, and a gone event is no failure") {
            let id = try await fixture.timed("Flaky", day: 10, 9)
            let model = await details(fixture, id)
            await fixture.change { $0.failing["calendar.event"] = "server_failed" }
            await model.reload()
            #expect(model.failed && model.event != nil)
            await fixture.change { $0.failing["calendar.event"] = nil }
            await fixture.change { $0.events.removeAll { $0["id"]?.string == id } }
            await model.reload()
            #expect(!model.failed && model.event == nil && model.loaded)
        }

        let invited = try await invitation(fixture, extra: ["can_propose": .bool(true)])
        try await step("an invitation is answered, not edited; the reply goes with its comment where it cannot be kept back") {
            let model = await details(fixture, invited)
            #expect(!model.canEdit && model.isInvitation && model.canAnswer && model.response == .needsAction)
            #expect(!model.canWithholdReply)
            try await model.answer(.tentative, sendReply: false, scope: .event, comment: "Late")
            #expect(await fixture.world.commands("calendar.respond").last?.params
                == ["id": invited, "answer": "tentative", "send": "yes", "comment": "Late"])
            #expect(model.response == .tentative)
        }
        try await step("where the reply can be kept back the owner's choice holds, and the reminder is set and taken away") {
            await fixture.change { $0.change(invited, ["can_withhold_reply": .bool(true)]) }
            let model = await details(fixture, invited)
            try await model.answer(.accepted, sendReply: false, scope: .occurrence("20261110T080000Z"), comment: "Hi")
            #expect(await fixture.world.commands("calendar.respond").last?.params
                == ["id": invited, "answer": "accept", "send": "no", "occurrence": "20261110T080000Z"])
            #expect(model.canEditReminder)
            try await model.setReminder(60, scope: .event)
            #expect(await fixture.world.commands("calendar.reminder").last?.params == ["id": invited, "minutes": "60"])
            #expect(model.event?.reminder == 60)
            try await model.setReminder(nil, scope: .event)
            #expect(await fixture.world.commands("calendar.reminder").last?.params == ["id": invited])
        }
        try await step("a time is proposed for one occurrence, with a note cut to the bound, and the answer goes with it") {
            await fixture.change { $0.change(invited, ["series": .bool(true), "occurrence": .string("20261110T080000Z")]) }
            let model = await details(fixture, invited)
            #expect(model.canPropose && model.ownProposal == nil)
            let event = try #require(model.event)
            var proposal = ProposeTimeModel(
                event: event, scope: .occurrence("20261110T080000Z"), phone: model.phone, maxNote: 20)
            proposal.start = utcTime(2026, 11, 10, 12)
            proposal.end = utcTime(2026, 11, 10, 13)
            proposal.answer = .decline
            proposal.note = "  Can we do it after lunch, please?  "
            #expect(proposal.sentNote == "Can we do it after l")
            try await model.propose(proposal)
            #expect(await fixture.world.commands("calendar.propose").last?.params == [
                "id": invited, "occurrence": "20261110T080000Z", "start": "2026-11-10T12:00:00Z",
                "end": "2026-11-10T13:00:00Z", "answer": "decline", "comment": "Can we do it after l"
            ])
            #expect(model.ownProposal?.start == utcTime(2026, 11, 10, 12) && model.response == .declined)
        }
        try await step("a proposal already declined is not made again") {
            let id = try await invitation(fixture, extra: [
                "own_proposal": .object([
                    "start": .string("2026-11-10T12:00:00Z"), "end": .string("2026-11-10T13:00:00Z"), "declined": .bool(true)
                ])
            ])
            let model = await details(fixture, id)
            #expect(model.canAnswer && !model.canPropose && !model.canForward)
            #expect(model.ownProposal?.declined == true)
        }
        try await step("the organiser takes or declines each guest's proposal, a guest's series and occurrence both shown") {
            let id = try await add(fixture, "Proposed", [
                "organizer": .object(["email": .string("anna@example.org")]),
                "attendees": .array([Self.person("maja.ek@example.org", "tentative"), Self.person("johan.berg@example.org", "tentative")]),
                "series": .bool(true), "occurrence": .string("20261110T080000Z"),
                "proposals": .array([
                    .object(["guest": .string("maja.ek@example.org"), "occurrence": .string("20261110T080000Z"),
                             "start": .string("2026-11-10T12:00:00Z"), "end": .string("2026-11-10T13:00:00Z"),
                             "note": .string("After lunch?")]),
                    .object(["guest": .string("maja.ek@example.org"),
                             "start": .string("2026-11-12T12:00:00Z"), "end": .string("2026-11-12T13:00:00Z")]),
                    .object(["guest": .string("johan.berg@example.org"),
                             "start": .string("2026-11-11T12:00:00Z"), "end": .string("2026-11-11T13:00:00Z")])
                ])
            ])
            let model = await details(fixture, id)
            #expect(model.proposals(for: "maja.ek@example.org").map(\.occurrence) == ["20261110T080000Z", nil])
            let maja = try #require(model.proposals(for: "MAJA.EK@example.org").first)
            #expect(maja.note == "After lunch?")
            let johan = try #require(model.proposals(for: "johan.berg@example.org").first)
            #expect(model.proposals(for: "nils@example.org").isEmpty)
            try await model.acceptProposal(maja)
            #expect(await fixture.world.commands("calendar.accept_proposal").map(\.params)
                == [["id": id, "occurrence": "20261110T080000Z", "guest": "maja.ek@example.org"]])
            #expect(model.event?.start == utcTime(2026, 11, 10, 12))
            try await model.declineProposal(johan)
            #expect(await fixture.world.commands("calendar.decline_proposal").map(\.params)
                == [["id": id, "guest": "johan.berg@example.org"]])
            #expect(model.proposals(for: "johan.berg@example.org").isEmpty)
        }
        try await step("an event is forwarded to everyone added or typed, with the note only where the forward carries one") {
            for (carriesNote, title) in [(false, "Quiet"), (true, "Noted")] {
                let id = try await fixture.timed(title, day: 10, 9)
                await fixture.change { $0.change(id, ["can_forward": .bool(true), "forward_note": .bool(carriesNote)]) }
                let event = try #require(try await fixture.app.client.event(id))
                let model = ForwardEventModel(app: fixture.app, event: event)
                await model.load()
                #expect(model.showsNote == carriesNote)
                #expect(!model.canSend, "no one to send it to")
                model.people = [Address(name: "Cy", email: "cy@example.org")]
                model.typing = "dee@example.org, CY@example.org"
                model.note = "  FYI  "
                #expect(model.recipients == ["cy@example.org", "dee@example.org"] && model.canSend)
                model.typing = "dee@example.org, not an address"
                #expect(!model.canSend, "what is typed and no address is not sent unseen")
                model.typing = "dee@example.org"
                try await model.send()
                let sent = try #require(await fixture.world.commands("calendar.forward").last?.params)
                #expect(sent["to"] == "cy@example.org, dee@example.org" && sent["comment"] == (carriesNote ? "FYI" : nil))
            }
            #expect(await fixture.world.commands("mail.people").allSatisfy { $0.params["account"] == fixture.anna })
        }
        try await step("deleting an invitation declines it, and a cancelled one is removed") {
            let id = try await invitation(fixture)
            let model = await details(fixture, id)
            #expect(model.canDecline)
            try await model.declineByDeleting(scope: .event)
            #expect(await fixture.world.commands("calendar.respond").last?.params
                == ["id": id, "answer": "decline", "remove": "yes"])
            #expect(model.event == nil)
            let cancelled = try await invitation(fixture, extra: [
                "status": .string("cancelled"), "can_answer": .bool(false), "can_remove": .bool(true)
            ])
            let gone = await details(fixture, cancelled)
            #expect(gone.canRemoveCancelled && !gone.canAnswer)
            try await gone.removeFromCalendar()
            #expect(await fixture.world.commands("calendar.remove_cancelled").map(\.params) == [["id": cancelled]])
            #expect(gone.event == nil)
        }
        try await step("a reply that failed is retried from the details") {
            let id = try await invitation(fixture, extra: ["reply_failed": .bool(true)])
            let model = await details(fixture, id)
            #expect(model.replyFailed)
            await fixture.change { $0.failing["calendar.retry_reply"] = "no_folder" }
            await #expect(throws: InvitationError.noDraftsFolder) { try await model.retryReply() }
            await fixture.change { $0.failing["calendar.retry_reply"] = nil }
            try await model.retryReply()
            #expect(!model.replyFailed)
        }
        try await step("deleting one occurrence names it, and deleting a meeting with guests cancels it") {
            let id = try await add(fixture, "Stand-up", [
                "series": .bool(true), "occurrence": .string("20261111T080000Z")
            ])
            let series = await details(fixture, id, occurrence: "20261111T080000Z")
            #expect(series.isSeries)
            try await series.delete(scope: try #require(series.occurrenceScope))
            #expect(await fixture.world.commands("calendar.delete").map(\.params)
                == [["id": id, "occurrence": "20261111T080000Z"]])
            #expect(series.event == nil)
            let own = try await meeting(fixture)
            let model = await details(fixture, own)
            try await model.delete(scope: .event)
            #expect(await fixture.world.commands("calendar.cancel_meeting").map(\.params) == [["id": own]])
            #expect(model.event == nil)
        }
        try await step("a conflict is applied again, kept as the server has it, or applied where it tells people") {
            let id = try await fixture.timed("Theirs", day: 10, 9)
            await fixture.change { $0.change(id, ["conflict": .number(2)]) }
            let model = await details(fixture, id)
            #expect(model.conflictChanges == 2)
            try await model.applyAgain()
            #expect(await fixture.world.commands("calendar.resolve").map(\.params) == [["id": id, "keep": "mine"]])
            #expect(model.conflictChanges == 0)
            await fixture.change { $0.change(id, ["conflict": .number(1), "tells": .number(3)]) }
            await model.reload()
            try await model.applyAgain()
            #expect(await fixture.world.commands("calendar.resolve_meeting").map(\.params) == [["id": id]])
            await fixture.change { $0.change(id, ["conflict": .number(1), "tells": .number(0)]) }
            await model.reload()
            try await model.discard()
            #expect(await fixture.world.commands("calendar.resolve").last?.params == ["id": id, "keep": "theirs"])
            #expect(model.conflictChanges == 0)
        }
        try await step("an edit saved while its server write waits shows as the owner made it, and a refused one offers Discard") {
            let id = try await fixture.timed("Waiting", day: 10, 9)
            let editor = EventEditorModel(
                app: fixture.app, editing: EventRequest(event: id, occurrence: nil), day: nil, calendar: phoneCalendar())
            await editor.load()
            editor.details.title = "Waiting moved"
            _ = try await editor.save(scope: .event)
            #expect(try await fixture.app.client.pendingEventChanges(account: fixture.anna) == 1)
            let model = await details(fixture, id)
            #expect(model.event?.title == "Waiting moved")
            await fixture.change { $0.change(id, ["change_failed": .bool(true)]) }
            await model.reload()
            #expect(model.changeFailed)
            try await model.discardFailedChange()
            #expect(await fixture.world.commands("calendar.discard_failed").map(\.params) == [["id": id]])
            #expect(!model.changeFailed)
        }
    }
}
