// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

/// Push, the diagnostics, the settings and the engine's work as the app reads and sends them.
@Suite struct PushAndDiagnosticsScenarioTests {
    private static let snapshot = JSONValue.object(["fields": .array([
        .object([
            "key": .string("focused"), "title": .string("Focused Inbox"), "group": .string("Mail"),
            "control": .string("toggle"), "value": .bool(true)
        ]),
        .object([
            "key": .string("calendars_via.a1"), "title": .string("Calendars come over"), "group": .string("Accounts"),
            "account": .string("a1"), "control": .string("select"), "value": .string("calDAV"),
            "choices": .array([.object(["value": .string("calDAV"), "title": .string("CalDAV")])])
        ])
    ])])

    @Test(.scenario) func pushDiagnosticsAndTheEnginesWork() async throws {
        let engine = ScriptedEngine()
        let client = try await started(engine)
        func sent(since before: Int) async -> [CommandRequest] { Array(await engine.commands.dropFirst(before)) }

        try await step("push status per account, a switch names its account, one without waiting says so, no push is the engine's code") {
            await engine.setScript { request, _ in
                switch request.command {
                case "push.status":
                    return [ScriptedEngine.result(.object(["offered": .bool(true), "accounts": .array([
                        .object([
                            "account": .string("a1"), "enabled": .bool(true), "guide": .string(""),
                            "address": .string("push-1@relay.example.org"), "address_active": .bool(true),
                            "address_dropped": .bool(false)
                        ]),
                        .object(["account": .string("a2"), "enabled": .bool(false)])
                    ])]))]
                case "push.enable":
                    return [ScriptedEngine.result(.object(["account": .string("a1"), "enabled": .bool(true)]))]
                case "push.disable":
                    return [ScriptedEngine.result(.object(["account": .string("a1"), "enabled": .bool(false)]))]
                case "push.address":
                    return [ScriptedEngine.result(.object(["address": .string("push-1@relay.example.org")]))]
                default: return [ScriptedEngine.result(.object([:]))]
                }
            }
            let before = await engine.commands.count
            let status = try await client.pushStatus()
            #expect(status == PushStatus(isOffered: true, accounts: [
                PushAccountStatus(account: "a1", isEnabled: true, guide: nil,
                    address: "push-1@relay.example.org", isAddressActive: true, isAddressDropped: false),
                PushAccountStatus(account: "a2", isEnabled: false, guide: nil, address: nil,
                    isAddressActive: false, isAddressDropped: false)
            ]))
            #expect(status.account("a2")?.isEnabled == false)
            _ = try await client.pushStatus(account: "a1")
            try await client.setPushToken(Data([0xde, 0xad, 0xbe, 0xef]))
            try #expect(await client.enablePush(account: "a1"))
            try #expect(await client.disablePush(account: "a1") == false)
            try #expect(await client.enablePush(account: "a1", wait: false))
            try #expect(await client.disablePush(account: "a1", wait: false) == false)
            _ = try await client.renewPush()
            try #expect(await client.pushAddress(account: "a1") == "push-1@relay.example.org")
            _ = try await client.pushAddress(account: "a1", join: "push-9@relay.example.org")
            try await client.removePushAddress(account: "a1")
            #expect(await sent(since: before) == [
                CommandRequest(command: "push.status"), CommandRequest(command: "push.status", params: ["account": "a1"]),
                CommandRequest(command: "push.token", params: ["token": "3q2+7w=="]),
                CommandRequest(command: "push.enable", params: ["account": "a1"]),
                CommandRequest(command: "push.disable", params: ["account": "a1"]),
                CommandRequest(command: "push.enable", params: ["account": "a1", "wait": "no"]),
                CommandRequest(command: "push.disable", params: ["account": "a1", "wait": "no"]),
                CommandRequest(command: "push.renew"),
                CommandRequest(command: "push.address", params: ["account": "a1"]),
                CommandRequest(command: "push.address", params: ["account": "a1", "join": "push-9@relay.example.org"]),
                CommandRequest(command: "push.address_remove", params: ["account": "a1"])
            ])

            await engine.setScript { _, _ in [ScriptedEngine.error("push_not_offered")] }
            await #expect(throws: ClientError.engine(code: "push_not_offered", message: "", payload: nil)) {
                _ = try await client.enablePush(account: "a1")
            }
        }

        try await step("renew says whether the engine finished and when to try again") {
            for (answer, finished) in [(JSONValue.object(["deferred": .bool(true)]), false),
                                       (.object(["deferred": .bool(false)]), true), (.object([:]), true)] {
                await engine.setScript { _, _ in [ScriptedEngine.result(answer)] }
                try #expect(await client.renewPush().finished == finished)
            }
            await engine.setScript { _, _ in
                [ScriptedEngine.result(.object(["deferred": .bool(false), "retry_at": .string("2026-12-12T10:15:00Z")]))]
            }
            try #expect(await client.renewPush().retryAt == Date(timeIntervalSince1970: 1_797_070_500))
            await engine.setScript { _, _ in [ScriptedEngine.result(.object([:]))] }
            try #expect(await client.renewPush().retryAt == nil)
        }

        try await step("a push-received answer of the wrong shape reads without trapping") {
            let answers: [Data] = [
                Data("{}".utf8), Data(#"{"account":1,"known":"yes","why":[],"notices":{}}"#.utf8),
                Data(#"{"notices":[{"account":"a","message":"m1","from":{"email":3},"subject":null}]}"#.utf8),
                Data(#"{"notices":[1,"x",null]}"#.utf8), Data("[]".utf8), Data("null".utf8)
            ]
            for answer in answers { _ = try? JSONDecoder().decode(PushReceived.self, from: answer) }
            let empty = try? JSONDecoder().decode(PushReceived.self, from: Data("{}".utf8))
            #expect(empty == PushReceived(account: "", isKnown: false, why: PushReceived.serverFailed, notices: []))
        }

        try await step("the export is the archive decoded, one that is no base64 is malformed") {
            await engine.setScript { _, _ in [ScriptedEngine.result(.object(["archive": .string("UEsDBA==")]))] }
            try #expect(await client.diagnosticsArchive() == Data([0x50, 0x4b, 0x03, 0x04]))
            await engine.setScript { _, _ in [ScriptedEngine.result(.object(["archive": .string("not base64!")]))] }
            await #expect(throws: ClientError.malformed) { _ = try await client.diagnosticsArchive() }
        }

        try await step("the journal is read page by page") {
            await engine.setScript { request, _ in
                let entry = { (time: String, code: String) -> JSONValue in
                    .object([
                        "time": .string(time), "account": .string("a1"), "area": .string("mail"), "code": .string(code),
                        "class": .string(code.isEmpty ? "" : "passing"), "retryable": .bool(code != "")
                    ])
                }
                guard request.cursor != nil else {
                    return [ScriptedEngine.result(.object(["entries": .array([entry("2026-11-22T10:00:00Z", "imap.net")])]), next: "v1.x")]
                }
                return [ScriptedEngine.result(.object(["entries": .array([entry("2026-11-22T09:00:00Z", "")])]))]
            }
            let before = await engine.commands.count
            let first = try await client.journal(limit: 1)
            #expect(first.entries == [JournalEntry(
                time: "2026-11-22T10:00:00Z", account: "a1", area: "mail", code: "imap.net", failure: .passing)])
            #expect(first.entries.first?.date == Date(timeIntervalSince1970: 1_795_341_600))
            #expect(first.next == "v1.x")
            let second = try await client.journal(cursor: first.next)
            #expect(second.entries.map(\.code) == [""] && second.next == nil)
            #expect(await sent(since: before) == [
                CommandRequest(command: "diagnostics.journal", params: ["limit": "1"]),
                CommandRequest(command: "diagnostics.journal", cursor: "v1.x")
            ])
        }

        try await step("a snapshot reads its fields and one key's value, sets send key and value, one that does not read is malformed") {
            await engine.setSettingsAnswer(.object(["snapshot": Self.snapshot]))
            let read = try await client.settingsSnapshot()
            #expect(read.fields.map(\.key) == ["focused", "calendars_via.a1"])
            #expect(read.fields.last?.account == "a1")
            #expect(read.fields.last?.choices == [EngineSettingChoice(value: "calDAV", title: "CalDAV")])
            #expect(read.value("focused") == .bool(true))
            #expect(read.value("nothing") == nil)
            try #expect(await client.setting("calendars_via.a1") == .string("calDAV"))

            let before = await engine.settingsRequests.count
            await engine.setSettingsAnswer(.object(["value": .bool(false)]))
            try #expect(await client.setSetting("notifications.a1", to: false) == .bool(false))
            _ = try await client.setSetting("signature.a1", to: "Jo")
            #expect(Array(await engine.settingsRequests.dropFirst(before)) == [
                .object(["operation": .string("settings.set"), "key": .string("notifications.a1"), "value": .bool(false)]),
                .object(["operation": .string("settings.set"), "key": .string("signature.a1"), "value": .string("Jo")])
            ])

            await engine.setSettingsAnswer(.object(["snapshot": .string("no")]))
            await #expect(throws: ClientError.malformed) { _ = try await client.settingsSnapshot() }
        }

        try await step("activity decodes: kinds, area, opened, waits for sign-in and owner, unknown kinds kept, negative counts none, synced-at") {
            let activity = try decode(AccountActivity.self, """
                { "account": "a1", "work": [
                  { "kind": "fetch_ahead", "folder": "f7", "done": 340, "total": 3258, "per_minute": 410 },
                  { "kind": "search", "waiting": "server" }
                ] }
                """)
            #expect(activity.account == "a1")
            #expect(activity.work == [
                EngineWork(kind: .fetchAhead, folder: "f7", done: 340, total: 3258, perMinute: 410),
                EngineWork(kind: .search, waiting: .server)
            ])
            let areas = try decode(AccountActivity.self, """
                { "account": "a1", "work": [
                  { "kind": "sync", "area": "folders" }, { "kind": "sync", "area": "calendar" },
                  { "kind": "sync", "area": "contacts" }, { "kind": "sync", "area": "protocol" },
                  { "kind": "sync", "area": "garden" }, { "kind": "sync", "folder": "f2" }
                ] }
                """)
            #expect(areas.work.map(\.area) == [.folders, .calendar, .contacts, .mailProtocol, .other("garden"), nil])
            let opened = try decode(AccountActivity.self, """
                { "account": "a1", "work": [ { "kind": "sync", "folder": "f2", "opened": true }, { "kind": "sync", "folder": "f3" } ] }
                """)
            #expect(opened.work.map(\.opened) == [true, false])
            let waits = try decode(AccountActivity.self, """
                { "account": "a1", "work": [ { "kind": "watch", "waiting": "sign_in" }, { "kind": "watch", "waiting": "owner" } ] }
                """)
            #expect(waits.work == [EngineWork(kind: .watch, waiting: .signIn), EngineWork(kind: .watch, waiting: .owner)])
            let unknown = try decode(AccountActivity.self, """
                { "account": "a1", "work": [ { "kind": "tidy_up", "waiting": "moon" } ] }
                """)
            #expect(unknown.work == [EngineWork(kind: .other("tidy_up"), waiting: .other("moon"))])
            let negative = try decode(AccountActivity.self, """
                { "account": "a1", "work": [ { "kind": "sync", "done": -4, "total": -1, "per_minute": -9 } ] }
                """)
            #expect(negative.work == [EngineWork(kind: .sync)])
            let sync = try decode(AccountSync.self, #"{ "state": "synced", "pending": 0, "synced_at": "2026-12-01T07:14:02Z" }"#)
            #expect(sync.syncedAt == Date(timeIntervalSince1970: 1_796_109_242))
            try #expect(decode(AccountSync.self, #"{ "state": "syncing", "pending": 0 }"#).syncedAt == nil)
        }

        try await step("the work summary: no work is none, totals are summed and held in bounds, waits are named by priority") {
            func summary(_ accounts: [String: [EngineWork]]) -> WorkSummary? {
                WorkSummary(accounts.map { AccountActivity(account: $0.key, work: $0.value) })
            }
            #expect(summary([:]) == nil)
            #expect(summary(["a1": [], "a2": []]) == nil)

            let checking = summary(["a1": [EngineWork(kind: .sync, folder: "f1")], "a2": [EngineWork(kind: .search)]])
            #expect(checking?.state == .checking && checking?.fraction == nil)

            let summed = summary([
                "a1": [EngineWork(kind: .fetchAhead, done: 100, total: 3000), EngineWork(kind: .sync, folder: "f1")],
                "a2": [EngineWork(kind: .sync, done: 20, total: 400)]
            ])
            #expect(summed?.state == .downloading(done: 120, total: 3400))
            #expect(summed?.fraction == 120.0 / 3400.0)

            let over = summary(["a1": [EngineWork(kind: .fetchAhead, done: 50, total: 10)]])
            #expect(over?.state == .downloading(done: 10, total: 10) && over?.fraction == 1)
            let huge = summary([
                "a1": [EngineWork(kind: .fetchAhead, done: .max, total: .max)],
                "a2": [EngineWork(kind: .fetchAhead, done: .max, total: .max)]
            ])
            #expect(huge?.fraction == 1)

            let queue = summary(["a1": [EngineWork(kind: .queue, done: 1, total: 4)]])
            #expect(queue?.state == .sending && queue?.fraction == 0.25)
            #expect(summary(["a1": [EngineWork(kind: .queue, done: 1, total: 4), EngineWork(kind: .sync, folder: "f1")]])?.state == .checking)

            let signIn = summary([
                "a1": [EngineWork(kind: .watch, waiting: .signIn)], "a2": [EngineWork(kind: .watch, waiting: .network)]
            ])
            #expect(signIn?.state == .waiting(.signIn))
            let everyWaiting = summary([
                "a1": [EngineWork(kind: .fetchAhead, done: 1, total: 9, waiting: .server)],
                "a2": [EngineWork(kind: .watch, waiting: .network)]
            ])
            #expect(everyWaiting?.state == .waiting(.network))
            #expect(summary(["a1": [EngineWork(kind: .search, waiting: .server)]])?.state == .waiting(.server))
            #expect(summary(["a1": [EngineWork(kind: .search, waiting: .server), EngineWork(kind: .sync)]])?.state == .checking)

            // Work the owner's settings hold off is their choice, not work.
            #expect(summary(["a1": [EngineWork(kind: .fetchAhead, waiting: .setting)]]) == nil)
            #expect(summary(["a1": [EngineWork(kind: .fetchAhead, waiting: .setting), EngineWork(kind: .sync)]])?.state == .checking)

            // A waiting piece is not downloading, and one waiting for a connection is work under way.
            let waiting = summary(["a1": [
                EngineWork(kind: .fetchAhead, done: 0, total: 100, waiting: .server), EngineWork(kind: .sync, folder: "f2")
            ]])
            #expect(waiting?.state == .checking && waiting?.fraction == nil)
            let sending = summary(["a1": [
                EngineWork(kind: .fetchAhead, done: 0, total: 100, waiting: .server), EngineWork(kind: .queue, done: 1, total: 2)
            ]])
            #expect(sending?.state == .sending)
            let alone = summary(["a1": [EngineWork(kind: .fetchAhead, done: 120, total: 3_788, waiting: .connection)]])
            #expect(alone?.state == .downloading(done: 120, total: 3_788))
            let beside = summary(["a1": [
                EngineWork(kind: .fetchAhead, done: 20, total: 100, waiting: .connection),
                EngineWork(kind: .sync, folder: "f2", waiting: .connection)
            ]])
            #expect(beside?.state == .downloading(done: 20, total: 100))
            #expect(summary(["a1": [EngineWork(kind: .sync, folder: "f2", waiting: .connection)]])?.state == .checking)
        }
    }
}
