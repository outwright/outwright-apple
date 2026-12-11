// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

/// The repeat as the engine gives it in parts (`rule_parts`) and takes it back: the app reads and
/// writes no RRULE text of its own.
@Suite struct RecurrenceRuleTests {
    private func started(_ engine: ScriptedEngine) async throws -> EngineClient {
        let client = EngineClient(connection: engine, name: "test", version: "1")
        _ = try await client.start()
        return client
    }

    /// The engine's JSON of a rule, as `calendar.edit` gives it (Go's `model.RecurrenceRule`).
    private static let engineParts: JSONValue = .object([
        "freq": .string("WEEKLY"), "interval": .number(2), "byDay": .array([
            .object(["weekday": .number(1), "ordinal": .number(0)]), .object(["weekday": .number(5), "ordinal": .number(-1)])
        ]), "until": .object(["kind": .string("utc"), "utc": .number(1_798_757_999)]), "weekStart": .number(7),
        "rscale": .string("GREGORIAN"), "skip": .string("BACKWARD"), "otherParts": .array([.string("X-OWN=kept")])
    ])

    @Test func theEditorOpensWithTheRuleInPartsAndTheZone() async throws {
        let engine = ScriptedEngine { _, _ in
            [ScriptedEngine.result(.object(["edit": .object([
                "calendar": .string("k1"), "title": .string("Series"), "start": .string("2026-11-20T09:00:00[Europe/Berlin]"),
                "end": .string("2026-11-20T10:00:00[Europe/Berlin]"), "show_as": .string("busy"),
                "rule": .string("FREQ=WEEKLY"), "rule_parts": Self.engineParts, "series": .bool(true),
                "zone": .string("Europe/Berlin")
            ])]))]
        }
        let edit = try await started(engine).editing("e1", wholeSeries: true)
        #expect(edit.zone == "Europe/Berlin")
        #expect(edit.ruleParts == RecurrenceRule(
            freq: .weekly, interval: 2, until: .utc(Date(timeIntervalSince1970: 1_798_757_999)),
            byDay: [WeekdayNum(weekday: 1), WeekdayNum(weekday: 5, ordinal: -1)], weekStart: 7, rscale: "GREGORIAN",
            skip: .backward, otherParts: ["X-OWN=kept"]))
    }

    /// A rule this app can't read (a frequency it does not know) is none in parts; its text is kept.
    @Test func aRuleTheAppCantReadIsKeptAsText() async throws {
        let engine = ScriptedEngine { _, _ in
            [ScriptedEngine.result(.object(["edit": .object([
                "calendar": .string("k1"), "start": .string("2026-11-20"), "end": .string("2026-11-20"),
                "rule": .string("FREQ=FORTNIGHTLY"), "rule_parts": .object(["freq": .string("FORTNIGHTLY")])
            ])]))]
        }
        let edit = try await started(engine).editing("e1", wholeSeries: true)
        #expect(edit.ruleParts == nil && edit.rule == "FREQ=FORTNIGHTLY")
    }

    /// An UNTIL this app can't read (a kind it does not know, a UTC time without its instant) makes
    /// the rule one it can't read, kept as text, never a rule without an end.
    @Test func aRuleWithAnUntilTheAppCantReadIsKeptAsText() async throws {
        for until: JSONValue in [
            .object(["kind": .string("lunar"), "wall": .object(["year": .number(2026), "month": .number(12), "day": .number(31)])]),
            .object(["kind": .string("utc")])
        ] {
            let engine = ScriptedEngine { _, _ in
                [ScriptedEngine.result(.object(["edit": .object([
                    "calendar": .string("k1"), "start": .string("2026-11-20"), "end": .string("2026-11-20"),
                    "rule": .string("FREQ=DAILY;UNTIL=20261231"),
                    "rule_parts": .object(["freq": .string("DAILY"), "until": until])
                ])]))]
            }
            let edit = try await started(engine).editing("e1", wholeSeries: true)
            #expect(edit.ruleParts == nil && edit.rule == "FREQ=DAILY;UNTIL=20261231", "\(until)")
        }
    }

    /// Each kind of UNTIL goes to the engine as its event time and comes back as it went.
    @Test func aSavedRuleComesBackAsItWent() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["id": .string("e9"), "holds": .bool(true)]))] }
        let client = try await started(engine)
        let wall = DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59, second: 0)
        for until: EditTime in [.day(year: 2026, month: 12, day: 31), .floating(wall), .zoned(wall, zone: "Europe/Stockholm"),
                                .utc(Date(timeIntervalSince1970: 1_798_757_999))] {
            let rule = RecurrenceRule(freq: .monthly, count: nil, until: until, byDay: [WeekdayNum(weekday: 2, ordinal: 2)])
            _ = try await client.save(EventSave(start: .day(year: 2026, month: 11, day: 10),
                                                end: .day(year: 2026, month: 11, day: 10), ruleParts: rule))
            let sent = try #require(await engine.commands.last?.params)
            #expect(sent["rule"] == nil)
            let parts = try #require(sent["rule_parts"])
            #expect(try JSONDecoder().decode(RecurrenceRule.self, from: Data(parts.utf8)) == rule, "\(until)")
        }
        _ = try await client.ruleHolds(
            calendar: "k1", rule: RecurrenceRule(freq: .daily), start: .day(year: 2026, month: 11, day: 10))
        let check = try #require(await engine.commands.last?.params)
        #expect(check["rule"] == nil && check["rule_parts"].flatMap {
            try? JSONDecoder().decode(RecurrenceRule.self, from: Data($0.utf8))
        } == RecurrenceRule(freq: .daily))
    }
}
