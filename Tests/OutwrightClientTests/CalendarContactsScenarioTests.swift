// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
@testable import OutwrightClient
import OutwrightClientFakes
import Testing

private func contact(_ id: String, _ name: String) -> JSONValue {
    .object(["id": .string(id), "account": .string("a1"), "book": .string("b1"), "name": .string(name),
             "emails": .array([]), "phones": .array([])])
}

/// The engine's JSON of a rule, as `calendar.edit` gives it (Go's `model.RecurrenceRule`).
private let engineParts: JSONValue = .object([
    "freq": .string("WEEKLY"), "interval": .number(2), "byDay": .array([
        .object(["weekday": .number(1), "ordinal": .number(0)]), .object(["weekday": .number(5), "ordinal": .number(-1)])
    ]), "until": .object(["kind": .string("utc"), "utc": .number(1_798_757_999)]), "weekStart": .number(7),
    "rscale": .string("GREGORIAN"), "skip": .string("BACKWARD"), "otherParts": .array([.string("X-OWN=kept")])
])

/// Calendar and contacts as the app reads and writes them through the engine.
@Suite struct CalendarContactsScenarioTests {
    @Test(.scenario) func eventsContactsAndAutoReplies() async throws {
        let engine = ScriptedEngine()
        let client = try await started(engine)

        try await step("a calendar feed that fails says why, an unknown reason is the server's") {
            await engine.setScript { _, _ in
                [ScriptedEngine.error("subscription_failed", payload: .object(["failure": .string("tooLarge")]))]
            }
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

        try await step("an event reads what its details show, one the calendar no longer holds is none") {
            await engine.setScript { request, _ in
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
            let event = try #require(try await client.event("e3", occurrence: "20261120"))
            #expect(event.allDay && event.startDay == "2026-11-20" && event.endDay == "2026-11-21")
            #expect(event.notes == "Pack" && event.reminder == 30 && event.rule == "FREQ=YEARLY")
            #expect(event.conflict == 2 && event.changeFailed && event.canWithholdReply && !event.canAnswer)
            #expect(event.zone == "Europe/Stockholm" && event.zoneOffset == 3_600)
            try #expect(await client.event("e4") == nil)
        }

        try await step("edit times read and write every kind, and a join link reads only as https with a host") {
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

            func join(_ value: String) throws -> URL? {
                let json = #"{"id":"e1","calendar":"k1","start":"2026-11-20T09:00:00Z","end":"2026-11-20T10:00:00Z","title":"Call","join":"\#(value)"}"#
                return try JSONDecoder().decode(CalendarEventRow.self, from: Data(json.utf8)).join
            }
            try #expect(join("https://meet.example.org/abc") == URL(string: "https://meet.example.org/abc"))
            for refused in ["http://meet.example.org/abc", "javascript:alert(1)", "https://user:pw@meet.example.org/abc", ""] {
                try #expect(join(refused) == nil, "\(refused)")
            }
        }

        try await step("a save sends the whole form, a rule goes as its parts and comes back as it went") {
            await engine.setScript { request, _ in
                [ScriptedEngine.result(.object(["id": .string(request.params["id"] ?? "e9"), "holds": .bool(true)]))]
            }
            let save = EventSave(
                occurrence: "20261120T080000Z", wholeSeries: false, calendar: "k1", title: "Planning",
                start: .zoned(DateComponents(year: 2026, month: 11, day: 20, hour: 9, minute: 0, second: 0), zone: "Europe/Stockholm"),
                end: .day(year: 2026, month: 11, day: 20), reminder: 0, showAs: "free", isPrivate: true,
                guests: [MailAddress(name: "Ek, Maja <x>", email: "maja@example.org"), MailAddress(email: "bo@example.org")],
                rule: "FREQ=DAILY")
            try #expect(await client.save(save) == "e9")
            let sent = try #require(await engine.commands.last)
            #expect(sent.command == "calendar.save")
            #expect(sent.params == [
                "scope": "occurrence", "occurrence": "20261120T080000Z", "calendar": "k1", "title": "Planning", "place": "",
                "notes": "", "start": "2026-11-20T09:00:00[Europe/Stockholm]", "end": "2026-11-20", "reminder": "0",
                "show_as": "free", "private": "yes", "guests": "Ek Maja x <maja@example.org>, bo@example.org",
                "rule": "FREQ=DAILY"
            ])

            let wall = DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59, second: 0)
            for until: EditTime in [.day(year: 2026, month: 12, day: 31), .floating(wall), .zoned(wall, zone: "Europe/Stockholm"),
                                    .utc(Date(timeIntervalSince1970: 1_798_757_999))] {
                let rule = RecurrenceRule(freq: .monthly, count: nil, until: until, byDay: [WeekdayNum(weekday: 2, ordinal: 2)])
                _ = try await client.save(EventSave(start: .day(year: 2026, month: 11, day: 10),
                                                    end: .day(year: 2026, month: 11, day: 10), ruleParts: rule))
                let params = try #require(await engine.commands.last?.params)
                #expect(params["rule"] == nil)
                let parts = try #require(params["rule_parts"])
                try #expect(JSONDecoder().decode(RecurrenceRule.self, from: Data(parts.utf8)) == rule, "\(until)")
            }
            _ = try await client.ruleHolds(
                calendar: "k1", rule: RecurrenceRule(freq: .daily), start: .day(year: 2026, month: 11, day: 10))
            let check = try #require(await engine.commands.last?.params)
            #expect(check["rule"] == nil && check["rule_parts"].flatMap {
                try? JSONDecoder().decode(RecurrenceRule.self, from: Data($0.utf8))
            } == RecurrenceRule(freq: .daily))
        }

        try await step("a recurrence rule opens in parts with its zone, an unreadable one and one with an unreadable until are kept as text") {
            await engine.setScript { _, _ in
                [ScriptedEngine.result(.object(["edit": .object([
                    "calendar": .string("k1"), "title": .string("Series"), "start": .string("2026-11-20T09:00:00[Europe/Berlin]"),
                    "end": .string("2026-11-20T10:00:00[Europe/Berlin]"), "show_as": .string("busy"),
                    "rule": .string("FREQ=WEEKLY"), "rule_parts": engineParts, "series": .bool(true),
                    "zone": .string("Europe/Berlin")
                ])]))]
            }
            let edit = try await client.editing("e1", wholeSeries: true)
            #expect(edit.zone == "Europe/Berlin")
            #expect(edit.ruleParts == RecurrenceRule(
                freq: .weekly, interval: 2, until: .utc(Date(timeIntervalSince1970: 1_798_757_999)),
                byDay: [WeekdayNum(weekday: 1), WeekdayNum(weekday: 5, ordinal: -1)], weekStart: 7, rscale: "GREGORIAN",
                skip: .backward, otherParts: ["X-OWN=kept"]))

            for (text, parts) in [
                ("FREQ=FORTNIGHTLY", JSONValue.object(["freq": .string("FORTNIGHTLY")])),
                ("FREQ=DAILY;UNTIL=20261231", .object([
                    "freq": .string("DAILY"),
                    "until": .object(["kind": .string("lunar"), "wall": .object(["year": .number(2026), "month": .number(12), "day": .number(31)])])
                ])),
                ("FREQ=DAILY;UNTIL=20261231", .object(["freq": .string("DAILY"), "until": .object(["kind": .string("utc")])]))
            ] {
                await engine.setScript { _, _ in
                    [ScriptedEngine.result(.object(["edit": .object([
                        "calendar": .string("k1"), "start": .string("2026-11-20"), "end": .string("2026-11-20"),
                        "rule": .string(text), "rule_parts": parts
                    ])]))]
                }
                let unreadable = try await client.editing("e1", wholeSeries: true)
                #expect(unreadable.ruleParts == nil && unreadable.rule == text, "\(text)")
            }
        }

        try await step("a contact reads what the card shows, a contact gone is none") {
            await engine.setScript { request, _ in
                guard request.command == "contacts.get", request.params == ["id": "c3"] else {
                    return [ScriptedEngine.error("not_found")]
                }
                let row: JSONValue = .object([
                    "id": .string("c3"), "account": .string("a1"), "book": .string("b1"), "name": .string("Maja Server"),
                    "given_name": .string("Maja"), "family_name": .string("Server"), "title": .string("Chef"),
                    "emails": .array([.object(["label": .string("work"), "value": .string("maja@example.org"), "origin": .number(0)])]),
                    "phones": .array([]),
                    "addresses": .array([.object(["label": .string("home"), "street": .string("Storgatan 1"), "postal_code": .string("222 22")])]),
                    "photo": .bool(true), "change_failed": .bool(true), "photo_failed": .bool(true), "version": .string("v7"),
                    "conflict": .object(["name": .string("Maja Mine"), "given_name": .string("Maja"), "family_name": .string("Mine"),
                                         "emails": .array([]), "phones": .array([])])
                ])
                return [ScriptedEngine.result(.object(["contact": row]))]
            }
            let maja = try #require(try await client.contact("c3"))
            #expect(maja.name == "Maja Server" && maja.details.familyName == "Server" && maja.details.title == "Chef")
            #expect(maja.details.emails == [ContactEntry(label: "work", value: "maja@example.org", origin: 0)])
            #expect(maja.details.addresses.first?.postalCode == "222 22" && maja.details.addresses.first?.origin == nil)
            #expect(maja.hasPhoto && maja.changeFailed && maja.photoFailed && maja.version == "v7")
            #expect(maja.conflict?.familyName == "Mine")
            try #expect(await client.contact("c4") == nil)
        }

        try await step("the contacts list reads every page, a person's events ask for their addresses") {
            await engine.setScript { request, _ in
                if request.command == "calendar.events" { return [ScriptedEngine.result(.object(["events": .array([])]))] }
                guard request.command == "contacts.list" else { return [ScriptedEngine.error("not_found")] }
                if request.cursor == "next" {
                    return [ScriptedEngine.result(.object(["contacts": .array([contact("c2", "Bo")])]))]
                }
                return [ScriptedEngine.result(.object(["contacts": .array([contact("c1", "Anna")])]), next: "next")]
            }
            let before = await engine.commands.count
            let all = try await client.contacts(books: ["b1", "b2"], query: "an")
            #expect(all.map(\.name) == ["Anna", "Bo"])
            let first = try #require(await engine.commands.dropFirst(before).first)
            #expect(first.params == ["books": "b1,b2", "query": "an", "limit": "500"])
            try #expect(await client.contacts(books: []).isEmpty, "no book chosen lists none")
            _ = try await client.contacts(withEmail: "maja@example.org")
            #expect(await engine.commands.contains { $0.params == ["email": "maja@example.org", "limit": "500"] })

            let from = Date(timeIntervalSince1970: 1_800_000_000)
            _ = try await client.events(from: from, to: from.addingTimeInterval(3_600), people: ["maja@example.org", "m@example.org"])
            #expect(await engine.commands.last?.params["people"] == "maja@example.org,m@example.org")
            try #expect(await client.events(from: from, to: from, people: []).isEmpty, "no one's events are none")
        }

        try await step("a save sends only what is given, a photo is its bytes or none") {
            await engine.setScript { request, _ in
                if request.command == "contacts.photo" {
                    let data = request.params["id"] == "c1" ? Data([0x89, 0x50]).base64EncodedString() : ""
                    return [ScriptedEngine.result(.object(["id": .string(request.params["id"] ?? ""), "data": .string(data)]))]
                }
                return [ScriptedEngine.result(.object(["contact": contact("c5", "Maja Ek")]))]
            }
            var save = ContactSave(id: "c5", version: "v7")
            save.familyName = "Ek"
            save.phones = [ContactEntry(label: "cell", value: "070 1", origin: 2)]
            save.photo = .remove
            try #expect(await client.saveContact(save).id == "c5")
            let sent = try #require(await engine.commands.last)
            #expect(sent.command == "contacts.save")
            #expect(sent.params["id"] == "c5" && sent.params["version"] == "v7" && sent.params["family_name"] == "Ek")
            #expect(sent.params["remove_photo"] == "yes" && sent.params["given_name"] == nil && sent.params["emails"] == nil)
            let phones = try #require(sent.params["phones"]?.data(using: .utf8))
            try #expect(JSONDecoder().decode([[String: String]].self, from: phones) == [["label": "cell", "value": "070 1", "origin": "2"]])

            var new = ContactSave(book: "b1")
            new.addresses = [ContactPlace(label: "work", street: "Storgatan 1")]
            new.photo = .set(Data([1, 2, 3]))
            _ = try await client.saveContact(new)
            let made = try #require(await engine.commands.last)
            #expect(made.params["book"] == "b1" && made.params["photo"] == Data([1, 2, 3]).base64EncodedString())
            #expect(made.params["id"] == nil && made.params["remove_photo"] == nil)

            try #expect(await client.contactPhoto("c1", fetch: true) == Data([0x89, 0x50]))
            #expect(await engine.commands.last?.params == ["id": "c1", "fetch": "yes"])
            try #expect(await client.contactPhoto("c2") == nil)
        }

        try await step("the ways on and the counts name their commands, the broadcast reads its ids") {
            await engine.setScript { request, _ in
                switch request.command {
                case "contacts.pending": [ScriptedEngine.result(.object(["count": .number(3)]))]
                case "contacts.books":
                    [ScriptedEngine.result(.object(["books": .array([.object([
                        "id": .string("b1"), "account": .string("a1"), "name": .string("Contacts"), "read_only": .bool(true),
                        "via": .string("graph")
                    ])])]))]
                default: [ScriptedEngine.result(.object(["id": .string("x")]))]
                }
            }
            try #expect(await client.pendingContactChanges(account: "a1") == 3)
            let books = try await client.addressBooks()
            #expect(books.first?.readOnly == true && books.first?.isGraph == true)
            try await client.discardFailedContactChange("c1")
            try await client.retryContactPhoto("c1")
            try await client.resolveContact("c1", keepMine: false)
            try await client.deleteContact("c1")
            try await client.lookForDAVAgain(account: "a1")
            let sent = await engine.commands.map { "\($0.command) \($0.params.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })" }
            #expect(sent.suffix(5) == [
                "contacts.discard_failed [\"id=c1\"]", "contacts.retry_photo [\"id=c1\"]",
                "contacts.resolve [\"id=c1\", \"keep=theirs\"]", "contacts.delete [\"id=c1\"]",
                "accounts.dav_lookup [\"account=a1\"]"
            ])

            let change = try #require(JSONValue.object([
                "account": .string("a1"), "added": .array([.string("c1")]), "changed": .array([]), "removed": .array([.string("c2")])
            ]).decode(ContactsBroadcast.self))
            #expect(change.account == "a1" && change.added == ["c1"] && change.removed == ["c2"] && change.changed.isEmpty)
        }

        try await step("auto-replies decode, the setting is sent as given") {
            func decode(_ json: String) throws -> AutoReplies { try JSONDecoder().decode(AutoReplies.self, from: Data(json.utf8)) }
            let enabled = try decode(
                #"{"account":"a1","enabled":true,"message":"Away","start":"2026-12-20T08:00:00Z","#
                    + #""end":"2027-01-07T08:00:00Z","canSchedule":true,"path":"manageSieve"}"#)
            #expect(enabled.enabled && enabled.message == "Away" && enabled.canSchedule && enabled.isOffered)
            #expect(enabled.start == Date(timeIntervalSince1970: 1_797_753_600))
            #expect(enabled.end == Date(timeIntervalSince1970: 1_799_308_800))
            let open = try decode(#"{"account":"a1","enabled":true,"message":"Away","path":"graph"}"#)
            #expect(open.start == nil && open.end == nil && open.isOffered)
            let backwards = try decode(
                #"{"account":"a1","start":"2027-01-07T08:00:00Z","end":"2026-12-20T08:00:00Z","path":"graph"}"#)
            #expect(backwards.start == nil && backwards.end == nil)
            try #expect(!decode(#"{"account":"a1","path":"none"}"#).isOffered)
            try #expect(!decode(#"{"account":"a1","path":""}"#).isOffered)

            let period = AutoReplySetting(
                enabled: true, message: "Away", start: Date(timeIntervalSince1970: 1_797_753_600),
                end: Date(timeIntervalSince1970: 1_799_308_800))
            #expect(period.params == [
                "enabled": "yes", "message": "Away", "start": "2026-12-20T08:00:00Z", "end": "2027-01-07T08:00:00Z"
            ])
            let outside = AutoReplySetting(enabled: false, message: "", audience: "all", externalMessage: "Out")
            #expect(outside.params == ["enabled": "no", "message": "", "audience": "all", "external_message": "Out"])
        }
    }
}
