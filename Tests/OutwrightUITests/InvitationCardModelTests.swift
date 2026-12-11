// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// The meeting card over the engine: what it says from `calendar.invitation`, the calendar around
/// the meeting, and the answers it sends. Whether a message gets a card and what the owner can do
/// are the engine's (its tests); the card shows what it is told.
@MainActor @Suite struct InvitationCardModelTests {
    /// The meeting, an hour on 20 November 2026 at 09:00 UTC, from Maja Ek.
    static func meeting(
        id: String = "e5", response: String = "needsAction", occurrence: String? = nil, title: String = "Planning"
    ) -> JSONValue {
        var event: [String: JSONValue] = [
            "id": .string(id), "calendar": .string("k1"), "start": .string("2026-11-20T09:00:00Z"),
            "end": .string("2026-11-20T10:00:00Z"), "title": .string(title), "place": .string("Room 4"),
            "status": .string("confirmed"), "show_as": .string("busy"), "invitation": .bool(true),
            "response": .string(response),
            "organizer": .object(["email": .string("maja.ek@example.org")]),
            "attendees": .array([
                .object(["name": .string("Maja Ek"), "email": .string("maja.ek@example.org"), "response": .string("accepted")]),
                .object(["name": .string("Bo"), "email": .string("bo@example.org"), "response": .string("accepted")])
            ])
        ]
        if let occurrence {
            event["occurrence"] = .string(occurrence)
            event["series"] = .bool(true)
        }
        return .object(event)
    }

    static func invitation(_ members: [String: JSONValue], event: JSONValue? = meeting()) -> JSONValue {
        var all: [String: JSONValue] = ["method": .string("request"), "shown": .bool(true)]
        if let event { all["event"] = event }
        for (key, value) in members { all[key] = value }
        return .object(all)
    }

    private func card(
        _ invitation: JSONValue, subject: String = "Invitation: Planning", events: [JSONValue] = []
    ) async throws -> (MailWorld, InvitationCardModel) {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            id = await mail.add(account, subject: subject, from: "maja.ek@example.org")
            await mail.setInvitation(id, invitation)
            await mail.setEvents(events, calendars: [.object(["id": .string("k1"), "name": .string("Work"),
                                                             "color": .string("#2F6FDB")])])
        }
        let model = InvitationCardModel(app: world.app, message: id)
        await model.reload()
        return (world, model)
    }

    @Test func theHeadlineSaysWhatTheMessageIs() async throws {
        let cases: [([String: JSONValue], Headline)] = [
            ([:], .invited),
            (["update": .bool(true), "time_moved": .bool(true)], .updated(timeMoved: true)),
            (["update": .bool(true)], .updated(timeMoved: false)),
            (["method": .string("cancel")], .cancelled),
            (["outdated": .bool(true)], .outdated),
            (["method": .string("reply"), "reply": .object(["email": .string("bo@example.org"), "response": .string("declined")])],
             .replied(name: "Bo", response: .declined))
        ]
        for (members, headline) in cases {
            let (_, model) = try await card(Self.invitation(members))
            #expect(model.headline == headline, "\(members)")
        }
    }

    @Test func theMeetingIsShownAsTheCalendarHoldsIt() async throws {
        let (_, model) = try await card(Self.invitation(["can_answer": .bool(true)]))
        #expect(model.isShown)
        #expect(model.title == "Planning")
        #expect(model.place == "Room 4")
        #expect(model.organizer == "Maja Ek")
        #expect(model.response == "needsAction")
        #expect(model.stripRange() != nil)
        #expect(!model.timeText.isEmpty)
    }

    /// A meeting the calendar no longer holds is named by the message's iCalendar, else its subject.
    @Test func aMeetingNotHeldIsNamedByTheMessage() async throws {
        let (_, given) = try await card(Self.invitation(["title": .string("Old planning")], event: nil))
        #expect(given.title == "Old planning")
        let (_, bySubject) = try await card(Self.invitation([:], event: nil), subject: "Accepted: Board")
        #expect(bySubject.title == "Accepted: Board")
        #expect(bySubject.meeting == nil)
    }

    @Test func aMessageTheEngineShowsNoCardForIsOrdinary() async throws {
        let (_, model) = try await card(Self.invitation(["shown": .bool(false)]))
        #expect(!model.isShown)
    }

    /// The strip shows the owner's other timed events at the meeting's time, never the meeting
    /// itself or an all-day event.
    @Test func aroundShowsClashes() async throws {
        let clash = JSONValue.object([
            "id": .string("e9"), "calendar": .string("k1"), "start": .string("2026-11-20T09:30:00Z"),
            "end": .string("2026-11-20T10:30:00Z"), "title": .string("Dentist")
        ])
        let allDay = JSONValue.object([
            "id": .string("e10"), "calendar": .string("k1"), "start": .string("2026-11-20"), "end": .string("2026-11-20"),
            "all_day": .bool(true), "title": .string("Holiday")
        ])
        let (_, model) = try await card(Self.invitation([:]), events: [Self.meeting(), clash, allDay])
        #expect(model.around.map(\.title) == ["Dentist"])
        #expect(model.color(of: try #require(model.event?.calendar)) == 0x2F6FDB)
    }

    /// An answer to one occurrence of a series names it; a reply goes wherever it can't be kept back.
    @Test func anAnswerGoesAsTheOwnerChose() async throws {
        let (world, model) = try await card(
            Self.invitation(["can_answer": .bool(true), "for_occurrence": .bool(true)],
                            event: Self.meeting(occurrence: "20261120T090000Z")))
        #expect(model.forOccurrence)
        try await model.answer(.decline, sendReply: false, forOccurrence: true, comment: "Away")
        try await model.answer(.tentative, sendReply: true, forOccurrence: false, comment: "Maybe")
        let sent = await world.commands("calendar.respond").map(\.params)
        #expect(sent.count == 2)
        #expect(sent.first?["occurrence"] == "20261120T090000Z")
        #expect(sent.first?["send"] == "yes")
        #expect(sent.first?["comment"] == "Away")
        #expect(sent.last?["occurrence"] == nil)
        #expect(sent.last?["answer"] == "tentative")
    }

    @Test func removeAndRetryGoToTheEngine() async throws {
        let (world, model) = try await card(
            Self.invitation(["method": .string("cancel"), "can_remove": .bool(true), "reply_failed": .bool(true)]))
        #expect(model.canRemove)
        #expect(model.replyFailed)
        try await model.removeFromCalendar()
        try await model.retryReply()
        #expect(await world.commands("calendar.remove_cancelled").map { $0.params["id"] } == ["e5"])
        #expect(await world.commands("calendar.retry_reply").map { $0.params["id"] } == ["e5"])
    }

    @Test func aRefusalSaysWhy() async throws {
        let (world, model) = try await card(Self.invitation(["can_answer": .bool(true)]))
        await world.mail.fail("calendar.retry_reply", code: "no_folder")
        await world.mail.fail("calendar.respond", code: "not_editable")
        await #expect(throws: InvitationError.noDraftsFolder) { try await model.retryReply() }
        await #expect(throws: InvitationError.readOnly) {
            try await model.answer(.accept, sendReply: true, forOccurrence: false)
        }
    }

    /// The meeting's own zone is noted when its clock differs from the phone's.
    @Test func theZoneIsNotedWhereItsClockDiffers() {
        var phone = Calendar(identifier: .gregorian)
        phone.timeZone = TimeZone(identifier: "Europe/Stockholm") ?? .gmt
        phone.locale = Locale(identifier: "en_US")
        let start = Date(timeIntervalSince1970: 1_795_165_200)
        let note = EventText.zoneNote(
            start: start, end: start.addingTimeInterval(3_600), zone: "America/New_York", offset: -5 * 3_600, phone: phone)
        #expect(note?.contains("Eastern") == true)
        #expect(EventText.zoneNote(
            start: start, end: start, zone: "Europe/Paris", offset: 3_600, phone: phone) == nil)
    }
}
