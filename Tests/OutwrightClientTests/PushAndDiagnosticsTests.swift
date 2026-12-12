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

@Suite struct PushTests {
    /// `push.received`'s answer of JSON of the wrong shape is read or refused, never a trap; one
    /// that leaves fields out reads as a push the engine could not handle.
    @Test func aPushReceivedAnswerOfTheWrongShapeReadsWithoutTrapping() {
        let answers: [Data] = [
            Data("{}".utf8), Data(#"{"account":1,"known":"yes","why":[],"notices":{}}"#.utf8),
            Data(#"{"notices":[{"account":"a","message":"m1","from":{"email":3},"subject":null}]}"#.utf8),
            Data(#"{"notices":[1,"x",null]}"#.utf8), Data("[]".utf8), Data("null".utf8)
        ]
        for answer in answers {
            _ = try? JSONDecoder().decode(PushReceived.self, from: answer)
        }
        let empty = try? JSONDecoder().decode(PushReceived.self, from: Data("{}".utf8))
        #expect(empty == PushReceived(account: "", isKnown: false, why: PushReceived.serverFailed, notices: []))
    }

    @Test func statusReadsWhatIsOfferedPerAccount() async throws {
        let engine = ScriptedEngine { _, _ in
            [ScriptedEngine.result(.object(["offered": .bool(true), "accounts": .array([
                .object([
                    "account": .string("a1"), "enabled": .bool(true), "offered": .bool(true), "guide": .string(""),
                    "address": .string("push-1@relay.example.org"), "address_active": .bool(true),
                    "address_dropped": .bool(false)
                ]),
                .object(["account": .string("a2"), "enabled": .bool(false), "offered": .bool(false)])
            ])]))]
        }
        let client = try await started(engine)
        let status = try await client.pushStatus()
        #expect(status == PushStatus(isOffered: true, accounts: [
            PushAccountStatus(account: "a1", isEnabled: true, isOffered: true, guide: nil,
                address: "push-1@relay.example.org", isAddressActive: true, isAddressDropped: false),
            PushAccountStatus(account: "a2", isEnabled: false, isOffered: false, guide: nil, address: nil,
                isAddressActive: false, isAddressDropped: false)
        ]))
        #expect(status.account("a2")?.isOffered == false)
        _ = try await client.pushStatus(account: "a1")
        #expect(await engine.commands == [
            CommandRequest(command: "push.status"), CommandRequest(command: "push.status", params: ["account": "a1"])
        ])
    }

    /// `push.renew` says whether the engine finished: an answer without the field (an older engine) is finished.
    @Test func renewSaysWhetherTheEngineFinished() async throws {
        for (answer, finished) in [(JSONValue.object(["deferred": .bool(true)]), false),
                                   (.object(["deferred": .bool(false)]), true), (.object([:]), true)] {
            let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(answer)] }
            let client = try await started(engine)
            #expect(try await client.renewPush().finished == finished)
        }
    }

    /// `push.renew` says when an account waiting after a failure may be tried again; nil without it.
    @Test func renewSaysWhenToTryAgain() async throws {
        let at = JSONValue.object(["deferred": .bool(false), "retry_at": .string("2026-12-12T10:15:00Z")])
        let client = try await started(ScriptedEngine { _, _ in [ScriptedEngine.result(at)] })
        #expect(try await client.renewPush().retryAt == Date(timeIntervalSince1970: 1_797_070_500))
        let none = try await started(ScriptedEngine { _, _ in [ScriptedEngine.result(.object([:]))] })
        #expect(try await none.renewPush().retryAt == nil)
    }

    @Test func theChangesNameTheirAccount() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "push.enable": return [ScriptedEngine.result(.object(["account": .string("a1"), "enabled": .bool(true)]))]
            case "push.disable": return [ScriptedEngine.result(.object(["account": .string("a1"), "enabled": .bool(false)]))]
            case "push.address": return [ScriptedEngine.result(.object(["address": .string("push-1@relay.example.org")]))]
            default: return [ScriptedEngine.result(.object([:]))]
            }
        }
        let client = try await started(engine)
        try await client.setPushToken(Data([0xde, 0xad, 0xbe, 0xef]))
        #expect(try await client.enablePush(account: "a1"))
        #expect(try await client.disablePush(account: "a1") == false)
        try await client.renewPush()
        #expect(try await client.pushAddress(account: "a1") == "push-1@relay.example.org")
        _ = try await client.pushAddress(account: "a1", join: "push-9@relay.example.org")
        try await client.removePushAddress(account: "a1")
        #expect(await engine.commands == [
            CommandRequest(command: "push.token", params: ["token": "3q2+7w=="]),
            CommandRequest(command: "push.enable", params: ["account": "a1"]),
            CommandRequest(command: "push.disable", params: ["account": "a1"]),
            CommandRequest(command: "push.renew"),
            CommandRequest(command: "push.address", params: ["account": "a1"]),
            CommandRequest(command: "push.address", params: ["account": "a1", "join": "push-9@relay.example.org"]),
            CommandRequest(command: "push.address_remove", params: ["account": "a1"])
        ])
    }

    @Test func noPushIsTheEnginesCode() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.error("push_not_offered")] }
        let client = try await started(engine)
        await #expect(throws: ClientError.engine(code: "push_not_offered", message: "", payload: nil)) {
            _ = try await client.enablePush(account: "a1")
        }
    }
}

@Suite struct DiagnosticsTests {
    @Test func theExportIsTheArchiveDecoded() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["archive": .string("UEsDBA==")]))] }
        #expect(try await started(engine).diagnosticsArchive() == Data([0x50, 0x4b, 0x03, 0x04]))
    }

    @Test func anArchiveThatIsNoBase64IsMalformed() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["archive": .string("not base64!")]))] }
        let client = try await started(engine)
        await #expect(throws: ClientError.malformed) { _ = try await client.diagnosticsArchive() }
    }

    @Test func theJournalIsReadPageByPage() async throws {
        let engine = ScriptedEngine { request, _ in
            let entry = { (time: String, code: String) -> JSONValue in
                .object([
                    "time": .string(time), "account": .string("a1"), "area": .string("mail"), "code": .string(code),
                    "retryable": .bool(code != "")
                ])
            }
            guard request.cursor != nil else {
                return [ScriptedEngine.result(.object(["entries": .array([entry("2026-11-22T10:00:00Z", "imap.net")])]), next: "v1.x")]
            }
            return [ScriptedEngine.result(.object(["entries": .array([entry("2026-11-22T09:00:00Z", "")])]))]
        }
        let client = try await started(engine)
        let first = try await client.journal(limit: 1)
        #expect(first.entries == [JournalEntry(
            time: "2026-11-22T10:00:00Z", account: "a1", area: "mail", code: "imap.net", isRetryable: true)])
        #expect(first.entries.first?.date == Date(timeIntervalSince1970: 1_795_341_600))
        #expect(first.next == "v1.x")
        let second = try await client.journal(cursor: first.next)
        #expect(second.entries.map(\.code) == [""])
        #expect(second.next == nil)
        #expect(await engine.commands == [
            CommandRequest(command: "diagnostics.journal", params: ["limit": "1"]),
            CommandRequest(command: "diagnostics.journal", cursor: "v1.x")
        ])
    }
}

@Suite struct SettingsHelpersTests {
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

    @Test func aSnapshotReadsItsFieldsAndOneKeysValue() async throws {
        let engine = ScriptedEngine()
        await engine.setSettingsAnswer(.object(["snapshot": Self.snapshot]))
        let client = try await started(engine)
        let read = try await client.settingsSnapshot()
        #expect(read.fields.map(\.key) == ["focused", "calendars_via.a1"])
        #expect(read.fields.last?.account == "a1")
        #expect(read.fields.last?.choices == [EngineSettingChoice(value: "calDAV", title: "CalDAV")])
        #expect(read.value("focused") == .bool(true))
        #expect(read.value("nothing") == nil)
        #expect(try await client.setting("calendars_via.a1") == .string("calDAV"))
        #expect(await engine.settingsRequests == [
            .object(["operation": .string("settings.get")]), .object(["operation": .string("settings.get")])
        ])
    }

    @Test func setsSendTheKeyAndTheValue() async throws {
        let engine = ScriptedEngine()
        await engine.setSettingsAnswer(.object(["value": .bool(false)]))
        let client = try await started(engine)
        #expect(try await client.setSetting("notifications.a1", to: false) == .bool(false))
        _ = try await client.setSetting("signature.a1", to: "Jo")
        #expect(await engine.settingsRequests == [
            .object(["operation": .string("settings.set"), "key": .string("notifications.a1"), "value": .bool(false)]),
            .object(["operation": .string("settings.set"), "key": .string("signature.a1"), "value": .string("Jo")])
        ])
    }

    @Test func aSnapshotThatDoesNotReadIsMalformed() async throws {
        let engine = ScriptedEngine()
        await engine.setSettingsAnswer(.object(["snapshot": .string("no")]))
        let client = try await started(engine)
        await #expect(throws: ClientError.malformed) { _ = try await client.settingsSnapshot() }
    }
}
