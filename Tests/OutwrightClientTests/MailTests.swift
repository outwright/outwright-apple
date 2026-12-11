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

private func rowJSON(_ id: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
    var row: [String: JSONValue] = [
        "id": .string(id), "thread": .string("t1"), "account": .string("a"), "folder": .string("f1"),
        "date": .string("2026-11-02T09:00:00Z"), "from": .object(["name": .string("Bo"), "email": .string("bo@example.org")]),
        "to": .array([]), "subject": .string("Hej"), "preview": .string("p"), "unread": .bool(true),
        "flagged": .bool(false), "has_attachments": .bool(false)
    ]
    row.merge(extra) { _, new in new }
    return .object(row)
}

@Suite struct MailTests {
    @Test func aListReadsItsRowsAndPages() async throws {
        let engine = ScriptedEngine { request, _ in
            guard request.command == "mail.list" else { return [ScriptedEngine.error("unknown_command")] }
            let row = rowJSON("m1", [
                "thread_count": .number(3), "focus": .string("other"), "protected": .bool(true),
                "not_sent": .string("recipient_refused"), "date": .string("2026-11-02T09:00:00.123Z")
            ])
            return [ScriptedEngine.result(.object(["messages": .array([row])]), next: "l1.next")]
        }
        let client = try await started(engine)
        let page = try await client.list(folder: "f1", focus: .other, filter: .unread, limit: 20)
        #expect(page.next == "l1.next")
        let row = try #require(page.rows.first)
        #expect(row.threadCount == 3)
        #expect(row.focus == .other)
        #expect(row.protected)
        #expect(row.notSent == .recipientRefused)
        #expect(row.date > Date(timeIntervalSince1970: 1_790_000_000))
        _ = try await client.list(folder: nil, cursor: "l1.next")
        #expect(await engine.commands == [
            CommandRequest(command: "mail.list", params: ["folder": "f1", "focus": "other", "filter": "unread", "limit": "20"]),
            CommandRequest(command: "mail.list", cursor: "l1.next")
        ])
    }

    @Test func testProtectedTooLargeIsDecoded() throws {
        let row = try #require(JSONValue.object([
            "id": .string("m1"), "not_sent": .string("protected_too_large")
        ]).decode(MailRow.self))
        #expect(row.notSent == .protectedTooLarge)
    }

    @Test func testProtectedBccIsDecoded() throws {
        let row = try #require(JSONValue.object([
            "id": .string("m1"), "not_sent": .string("protected_bcc")
        ]).decode(MailRow.self))
        #expect(row.notSent == .protectedBcc)
    }

    @Test func submissionRefusalsAreDecoded() throws {
        for (code, reason) in [("submission_off", NotSentReason.submissionOff),
                               ("submission_not_granted", .submissionNotGranted)] {
            let row = try #require(JSONValue.object([
                "id": .string("m1"), "not_sent": .string(code)
            ]).decode(MailRow.self))
            #expect(row.notSent == reason)
        }
    }

    @Test func testMaybeSentIsDecoded() throws {
        let row = try #require(JSONValue.object([
            "id": .string("m1"), "not_sent": .string("maybe_sent")
        ]).decode(MailRow.self))
        #expect(row.notSent == .maybeSent)
    }

    /// A row is the sender's text but for its ids: what it lacks or holds wrongly is read as nothing.
    @Test func aRowWithMissingOrUnknownFieldsStillReads() throws {
        let row = try #require(JSONValue.object([
            "id": .string("m1"), "date": .string("not a date"), "focus": .string("elsewhere"),
            "not_sent": .string("a_reason_from_a_newer_engine"), "thread_count": .number(-4), "to_more": .number(-1)
        ]).decode(MailRow.self))
        #expect(row.date == .distantPast)
        #expect(row.focus == nil)
        #expect(row.notSent == .unknown)
        #expect(row.threadCount == 1)
        #expect(row.toMore == 0)
        #expect(JSONValue.object(["subject": .string("no id")]).decode(MailRow.self) == nil)
    }

    @Test func aChangeRunsItsCommand() async throws {
        let engine = ScriptedEngine { request, _ in
            let ids = (request.params["ids"] ?? "").split(separator: ",").map { JSONValue.object(["id": .string(String($0)), "outcome": .string("ok")]) }
            return [ScriptedEngine.result(.object(["results": .array(ids)]))]
        }
        let client = try await started(engine)
        for change in [
            MailChange.read(["m1"], true), .flagged(["m1"], false), .move(["m1", "m2"], folder: "f3"), .archive(["m1"]),
            .delete(["m2"]), .report(["m1"], .junk), .report(["m1", "m2"], .phishing), .report(["m2"], .notJunk)
        ] {
            #expect(try await client.change(change).allSatisfy(\.isOK))
        }
        #expect(try await client.change(.delete([])).isEmpty)
        #expect(await engine.commands == [
            CommandRequest(command: "mail.mark", params: ["ids": "m1", "read": "yes"]),
            CommandRequest(command: "mail.mark", params: ["ids": "m1", "flagged": "no"]),
            CommandRequest(command: "mail.move", params: ["ids": "m1,m2", "folder": "f3"]),
            CommandRequest(command: "mail.archive", params: ["ids": "m1"]),
            CommandRequest(command: "mail.delete", params: ["ids": "m2"]),
            CommandRequest(command: "mail.report", params: ["ids": "m1"]),
            CommandRequest(command: "mail.report", params: ["ids": "m1,m2", "phishing": "yes"]),
            CommandRequest(command: "mail.report", params: ["ids": "m2", "notJunk": "yes"])
        ])
    }

    @Test func foldersReadTheirTreeAndFavourites() async throws {
        let engine = ScriptedEngine { _, _ in
            [ScriptedEngine.result(.object(["folders": .array([
                .object(["id": .string("f1"), "account": .string("a"), "name": .string("INBOX"), "path": .string("INBOX"),
                    "kind": .string("inbox"), "unread": .number(2), "favorite": .bool(true)]),
                .object(["id": .string("f2"), "account": .string("a"), "name": .string("Old"), "path": .string("Work/Old"),
                    "parent": .string("f3"), "kind": .string("a_kind_from_a_newer_engine"), "unread": .number(-1)])
            ])]))]
        }
        let folders = try await started(engine).folders()
        #expect(folders.map(\.kind) == [.inbox, .other])
        #expect(folders.first?.favorite == true)
        #expect(folders.last?.parent == "f3")
        #expect(folders.last?.unread == 0)
    }

    @Test func aBroadcastReadsWhatChanged() throws {
        let change = try #require(JSONValue.object([
            "account": .string("a"), "folder": .string("f7"), "added": .array([.string("m91")]),
            "changed": .array([.string("m12")]), "threads": .array([.string("t12"), .string("t91")]), "unread": .number(4)
        ]).decode(MailBroadcast.self))
        #expect(change.messages == ["m91", "m12"])
        #expect(change.threads == ["t12", "t91"])
        #expect(change.removed.isEmpty)
        #expect(change.unread == 4)
    }

    @Test func olderMailFailingIsTheEnginesCode() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.error("server_failed")] }
        let client = try await started(engine)
        await #expect(throws: ClientError.engine(code: "server_failed", message: "", payload: nil)) {
            _ = try await client.fetchOlder(folder: nil)
        }
    }
}
