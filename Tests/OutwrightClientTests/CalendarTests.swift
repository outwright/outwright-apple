// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

private func started(_ engine: ScriptedEngine) async throws -> EngineClient {
    let client = EngineClient(connection: engine, name: "test", version: "1")
    _ = try await client.start()
    return client
}

@Suite struct CalendarTests {
    @Test func editTimesReadAndWriteEveryKind() throws {
        for text in ["2026-11-20", "2026-11-20T09:00:00", "2026-11-20T08:00:00Z", "2026-11-20T09:30:00[Europe/Stockholm]",
                     "2026-03-29T02:30:00[W. Europe Standard Time]"] {
            #expect(EditTime(text: text)?.text == text, "\(text)")
        }
        #expect(EditTime(text: "2026-11-20") == .day(year: 2026, month: 11, day: 20))
        guard case let .zoned(wall, zone)? = EditTime(text: "2026-11-20T09:30:00[Europe/Stockholm]") else {
            Issue.record("not a zoned time")
            return
        }
        #expect(zone == "Europe/Stockholm" && wall.hour == 9 && wall.minute == 30)
        for bad in ["", "2026-13-01", "2026-11-20T25:00:00", "2026-11-20Z", "2026-11-20[Europe/Stockholm]",
                    "2026-11-20T09:00:00[]", "2026-11-20T09:00:00[a\nb]", "20261120", "2026-11-20T09:00"] {
            #expect(EditTime(text: bad) == nil, "\(bad)")
        }
    }

    @Test func anEventReadsWhatTheDetailsShow() async throws {
        let engine = ScriptedEngine { request, _ in
            guard request.command == "calendar.event", request.params == ["id": "e3", "occurrence": "20261120"] else {
                return [ScriptedEngine.error("not_found")]
            }
            let event: JSONValue = .object([
                "id": .string("e3"), "calendar": .string("k1"), "start": .string("2026-11-20"), "end": .string("2026-11-21"),
                "all_day": .bool(true), "title": .string("Trip"), "notes": .string("Pack"), "reminder": .number(30),
                "rule": .string("FREQ=YEARLY"), "conflict": .number(2), "change_failed": .bool(true),
                "can_withhold_reply": .bool(true), "zone": .string("Europe/Stockholm"), "zone_offset": .number(3_600)
            ])
            return [ScriptedEngine.result(.object(["event": event]))]
        }
        let client = try await started(engine)
        let event = try #require(try await client.event("e3", occurrence: "20261120"))
        #expect(event.allDay && event.startDay == "2026-11-20" && event.endDay == "2026-11-21")
        #expect(event.notes == "Pack" && event.reminder == 30 && event.rule == "FREQ=YEARLY")
        #expect(event.conflict == 2 && event.changeFailed && event.canWithholdReply && !event.canAnswer)
        #expect(event.zone == "Europe/Stockholm" && event.zoneOffset == 3_600)
        #expect(try await client.event("e4") == nil, "an event the calendar no longer holds is none")
    }

    @Test func aSaveSendsTheWholeForm() async throws {
        let engine = ScriptedEngine { request, _ in
            [ScriptedEngine.result(.object(["id": .string(request.params["id"] ?? "e9")]))]
        }
        let client = try await started(engine)
        let save = EventSave(
            occurrence: "20261120T080000Z", wholeSeries: false, calendar: "k1", title: "Planning",
            start: .zoned(DateComponents(year: 2026, month: 11, day: 20, hour: 9, minute: 0, second: 0), zone: "Europe/Stockholm"),
            end: .day(year: 2026, month: 11, day: 20), reminder: 0, showAs: "free", isPrivate: true,
            guests: [MailAddress(name: "Ek, Maja <x>", email: "maja@example.org"), MailAddress(email: "bo@example.org")],
            rule: "FREQ=DAILY")
        #expect(try await client.save(save) == "e9")
        let sent = try #require(await engine.commands.last)
        #expect(sent.command == "calendar.save")
        #expect(sent.params == [
            "scope": "occurrence", "occurrence": "20261120T080000Z", "calendar": "k1", "title": "Planning", "place": "",
            "notes": "", "start": "2026-11-20T09:00:00[Europe/Stockholm]", "end": "2026-11-20", "reminder": "0",
            "show_as": "free", "private": "yes", "guests": "Ek Maja x <maja@example.org>, bo@example.org",
            "rule": "FREQ=DAILY"
        ])
    }

    @Test func aFeedThatFailsSaysWhy() async throws {
        let engine = ScriptedEngine { _, _ in
            [ScriptedEngine.error("subscription_failed", payload: .object(["failure": .string("tooLarge")]))]
        }
        let client = try await started(engine)
        await #expect(throws: ClientError.engine(
            code: "subscription_failed", message: "", payload: .object(["failure": .string("tooLarge")]))) {
            try await client.previewSubscription("https://example.org/c.ics")
        }
        let row = try #require(JSONValue.object([
            "id": .string("k5"), "name": .string("Feed"), "color": .string("#2E9E6B"), "subscribed": .bool(true),
            "failure": .string("somethingNew"), "host": .string("example.org"), "fetched_at": .string("2026-11-20T08:00:00Z")
        ]).decode(CalendarRow.self))
        #expect(row.feedFailure == .server, "a reason this client does not know is the server's")
        #expect(row.host == "example.org" && row.fetchedAt != nil && row.rgb == 0x2E9E6B)
    }
}
