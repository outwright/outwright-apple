// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightClient

private func rowJSON(_ id: String, date: String = "2026-11-02T09:00:00Z", _ extra: [String: JSONValue] = [:]) -> JSONValue {
    var row: [String: JSONValue] = [
        "id": .string(id), "thread": .string("t1"), "account": .string("a"), "folder": .string("f1"),
        "date": .string(date), "from": .object(["name": .string("Bo"), "email": .string("bo@example.org")]),
        "to": .array([]), "subject": .string("Hej"), "preview": .string("p"), "unread": .bool(true),
        "flagged": .bool(false), "has_attachments": .bool(false)
    ]
    row.merge(extra) { _, new in new }
    return .object(row)
}

/// A daemon of the same major from before the params `missing` (by command): its catalog, the
/// contract's, lists none of them, and it refuses each as the engine refuses a param it takes none
/// of. Every command it takes answers `answer`.
private func olderDaemon(
    without missing: [String: Set<String>], answer: @escaping @Sendable (CommandRequest) -> JSONValue
) async throws -> ScriptedEngine {
    let contract = try #require(EngineContract.current)
    let catalog = JSONValue.object(["commands": .array(contract.commands.values.map { command in
        .object([
            "name": .string(command.name),
            "params": .array(command.params.filter { !(missing[command.name] ?? []).contains($0.name) }.map {
                .object(["name": .string($0.name), "kind": .string($0.kind)])
            })
        ])
    })])
    let engine = ScriptedEngine { request, _ in
        if request.command == "commands" { return [ScriptedEngine.result(catalog)] }
        if let name = request.params.keys.first(where: { (missing[request.command] ?? []).contains($0) }) {
            return [ScriptedEngine.error("resolve_failed", "\(request.command) takes no param \(name)")]
        }
        return [ScriptedEngine.result(answer(request))]
    }
    await engine.holdToNoContract()
    return engine
}

/// Whether an error is the client's refusal of what the daemon can't take as asked.
private func refused(_ error: any Error) -> Bool {
    guard case let .engine(code, _, _) = error as? ClientError else { return false }
    return code == "resolve_failed"
}

private let structuredSearch: Set<String> = ["text", "people", "direction", "unread", "flagged", "attachment", "before"]

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

/// Mail as the app reads and changes it through the engine: folders and their sync, lists, rows and
/// what they say, changes, and a newer app against an older daemon.
@Suite struct MailScenarioTests {
    @Test(.scenario) func foldersListsAndChanges() async throws {
        let engine = ScriptedEngine()
        let client = try await started(engine)
        func sent(since before: Int) async -> [CommandRequest] { Array(await engine.commands.dropFirst(before)) }

        try await step("folders read their tree and favourites, their sync and alerts, an unknown kind or mode is none") {
            await engine.setScript { _, _ in
                [ScriptedEngine.result(.object(["folders": .array([
                    .object(["id": .string("f1"), "account": .string("a"), "name": .string("INBOX"), "path": .string("INBOX"),
                        "kind": .string("inbox"), "unread": .number(2), "favorite": .bool(true)]),
                    .object(["id": .string("f2"), "account": .string("a"), "name": .string("Old"), "path": .string("Work/Old"),
                        "parent": .string("f3"), "kind": .string("a_kind_from_a_newer_engine"), "unread": .number(-1),
                        "sync": .string("on_open"), "alerts": .bool(true)]),
                    .object(["id": .string("f4"), "account": .string("a"), "name": .string("Rules"), "kind": .string("other"),
                        "sync": .string("none")]),
                    .object(["id": .string("f5"), "account": .string("a"), "name": .string("New"), "kind": .string("other"),
                        "sync": .string("a_mode_from_a_newer_engine")])
                ])]))]
            }
            let folders = try await client.folders()
            #expect(folders.map(\.kind) == [.inbox, .other, .other, .other])
            #expect(folders.first?.favorite == true)
            #expect(folders[1].parent == "f3")
            #expect(folders[1].unread == 0)
            #expect(folders.map(\.sync) == [nil, .onOpen, MailFolderSync.none, nil])
            #expect(folders.map(\.alerts) == [false, true, false, false])
        }

        try await step("a folder's sync is set through the engine, and push says whether it covers the folders") {
            await engine.setScript { request, _ in
                [ScriptedEngine.result(.object(["id": .string(request.params["folder"] ?? ""), "account": .string("a"),
                    "name": .string("Rules"), "kind": .string("other"), "sync": .string("kept"), "alerts": .bool(true)]))]
            }
            let before = await engine.commands.count
            let set = try await client.setFolderSync("f1", mode: .kept, alerts: true)
            #expect(set.sync == .kept && set.alerts)
            _ = try await client.setFolderSync("f1", alerts: false)
            #expect(await sent(since: before) == [
                CommandRequest(command: "mail.folder_sync", params: ["folder": "f1", "mode": "kept", "alerts": "yes"]),
                CommandRequest(command: "mail.folder_sync", params: ["folder": "f1", "alerts": "no"])
            ])
            let row = try #require(JSONValue.object(["account": .string("a"), "enabled": .bool(true), "folders": .bool(true)])
                .decode(PushAccountStatus.self))
            #expect(row.coversFolders)
            let older = try #require(JSONValue.object(["account": .string("a"), "enabled": .bool(true)]).decode(PushAccountStatus.self))
            #expect(!older.coversFolders)
        }

        try await step("a list reads its rows and pages, headers in order, and a row with missing or unknown fields still reads") {
            await engine.setScript { request, _ in
                guard request.command == "mail.list" else { return [ScriptedEngine.error("unknown_command")] }
                let row = rowJSON("m1", date: "2026-11-02T09:00:00.123Z", [
                    "thread_count": .number(3), "focus": .string("other"), "protected": .bool(true),
                    "not_sent": .string("recipient_refused")
                ])
                return [ScriptedEngine.result(.object(["messages": .array([row])]), next: "l1.next")]
            }
            let before = await engine.commands.count
            let page = try await client.list(folder: "f1", focus: .other, filter: .unread, limit: 20)
            #expect(page.next == "l1.next")
            let row = try #require(page.rows.first)
            #expect(row.threadCount == 3 && row.focus == .other && row.protected && row.notSent == .recipientRefused)
            #expect(row.date > Date(timeIntervalSince1970: 1_790_000_000))
            _ = try await client.list(folder: nil, cursor: "l1.next")
            #expect(await sent(since: before) == [
                CommandRequest(command: "mail.list", params: ["folder": "f1", "focus": "other", "filter": "unread", "limit": "20"]),
                CommandRequest(command: "mail.list", cursor: "l1.next")
            ])

            let message = try #require(JSONValue.object([
                "id": .string("m1"),
                "headers": .array([
                    .object(["name": .string("Received"), "value": .string("from a.example.org")]),
                    .object(["name": .string("Subject"), "value": .string("Hej")])
                ])
            ]).decode(MailMessage.self))
            #expect(message.headers == [
                MailHeaderField(name: "Received", value: "from a.example.org"), MailHeaderField(name: "Subject", value: "Hej")
            ])
            try #expect(#require(JSONValue.object(["id": .string("m2")]).decode(MailMessage.self)).headers.isEmpty)

            // A row is the sender's text but for its ids: what it lacks or holds wrongly is read as nothing.
            let odd = try #require(JSONValue.object([
                "id": .string("m1"), "date": .string("not a date"), "focus": .string("elsewhere"),
                "not_sent": .string("a_reason_from_a_newer_engine"), "thread_count": .number(-4), "to_more": .number(-1)
            ]).decode(MailRow.self))
            #expect(odd.date == .distantPast && odd.focus == nil && odd.notSent == .unknown)
            #expect(odd.threadCount == 1 && odd.toMore == 0)
            #expect(JSONValue.object(["subject": .string("no id")]).decode(MailRow.self) == nil)
        }

        try await step("a message's refusals decode as typed values") {
            let reasons: [(String, NotSentReason)] = [
                ("protected_too_large", .protectedTooLarge), ("protected_bcc", .protectedBcc),
                ("submission_off", .submissionOff), ("submission_not_granted", .submissionNotGranted),
                ("maybe_sent", .maybeSent)
            ]
            for (code, reason) in reasons {
                let row = try #require(JSONValue.object(["id": .string("m1"), "not_sent": .string(code)]).decode(MailRow.self))
                #expect(row.notSent == reason, "\(code)")
            }
        }

        try await step("a change runs its command, block is sent as a mail block, a broadcast reads what changed") {
            await engine.setScript { request, _ in
                let ids = (request.params["ids"] ?? "").split(separator: ",").map {
                    JSONValue.object(["id": .string(String($0)), "outcome": .string("ok")])
                }
                return [ScriptedEngine.result(.object(["results": .array(ids)]))]
            }
            let before = await engine.commands.count
            for change in [
                MailChange.read(["m1"], true), .flagged(["m1"], false), .move(["m1", "m2"], folder: "f3"), .archive(["m1"]),
                .delete(["m2"]), .report(["m1"], .junk), .report(["m1", "m2"], .phishing), .report(["m2"], .notJunk),
                .block(["m1"])
            ] {
                try #expect(await client.change(change).allSatisfy(\.isOK))
            }
            try #expect(await client.change(.delete([])).isEmpty)
            #expect(await sent(since: before) == [
                CommandRequest(command: "mail.mark", params: ["ids": "m1", "read": "yes"]),
                CommandRequest(command: "mail.mark", params: ["ids": "m1", "flagged": "no"]),
                CommandRequest(command: "mail.move", params: ["ids": "m1,m2", "folder": "f3"]),
                CommandRequest(command: "mail.archive", params: ["ids": "m1"]),
                CommandRequest(command: "mail.delete", params: ["ids": "m2"]),
                CommandRequest(command: "mail.report", params: ["ids": "m1"]),
                CommandRequest(command: "mail.report", params: ["ids": "m1,m2", "phishing": "yes"]),
                CommandRequest(command: "mail.report", params: ["ids": "m2", "notJunk": "yes"]),
                CommandRequest(command: "mail.block", params: ["ids": "m1"])
            ])

            let change = try #require(JSONValue.object([
                "account": .string("a"), "folder": .string("f7"), "added": .array([.string("m91")]),
                "changed": .array([.string("m12")]), "threads": .array([.string("t12"), .string("t91")]), "unread": .number(4)
            ]).decode(MailBroadcast.self))
            #expect(change.messages == ["m91", "m12"] && change.threads == ["t12", "t91"])
            #expect(change.removed.isEmpty && change.unread == 4)

            await engine.setScript { _, _ in [ScriptedEngine.error("server_failed")] }
            await #expect(throws: ClientError.engine(code: "server_failed", message: "", payload: nil)) {
                _ = try await client.fetchOlder(folder: nil)
            }
        }

        try await step("an unsubscribe decodes, an unreadable one is none") {
            func unsubscribe(_ field: String) throws -> MailUnsubscribe? {
                let json = #"{"id":"m1","subject":"Weekly"\#(field.isEmpty ? "" : ",\"unsubscribe\":" + field)}"#
                return try JSONDecoder().decode(MailMessage.self, from: Data(json.utf8)).unsubscribe
            }
            try #expect(unsubscribe(#"{"kind":"oneClick","list":"Weekly News"}"#) == MailUnsubscribe(kind: .oneClick, list: "Weekly News"))
            try #expect(unsubscribe(#"{"kind":"mail","list":"News","done":true}"#) == MailUnsubscribe(kind: .mail, list: "News", done: true))
            #expect(
                try unsubscribe(#"{"kind":"link","list":"News","link":"https://example.org/leave"}"#)
                    == MailUnsubscribe(kind: .link, list: "News", link: URL(string: "https://example.org/leave")))
            for unreadable in [
                #"{"kind":"link","list":"News","link":"http://example.org/leave"}"#, #"{"kind":"link","list":"News"}"#,
                #"{"kind":"fax","list":"News"}"#, ""
            ] {
                try #expect(unsubscribe(unreadable) == nil)
            }
        }

        try await step("a proposal of a new time and a forward are read, the commands send what the engine takes") {
            let meeting = try decode(CalendarEventRow.self, """
                {"id":"e1","calendar":"k1","start":"2026-11-20T09:00:00Z","end":"2026-11-20T10:00:00Z",
                 "proposals":[
                   {"guest":"maja@example.org","occurrence":"20261120T090000Z","start":"2026-11-20T13:00:00Z",
                    "end":"2026-11-20T14:00:00Z","note":"After lunch?"},
                   {"guest":"bo@example.org","start":"2026-11-21","end":"2026-11-22"},
                   {"guest":"x@example.org","start":"not a time","end":"2026-11-20T14:00:00Z"}],
                 "can_forward":true,"forward_note":true}
                """)
            #expect(meeting.proposals.count == 2, "a proposal whose times are none is left out")
            let first = try #require(meeting.proposals.first)
            #expect(first.guest == "maja@example.org" && first.occurrence == "20261120T090000Z")
            #expect(first.start == Date(timeIntervalSince1970: 1_795_179_600) && !first.allDay)
            #expect(first.end.timeIntervalSince(first.start) == 3_600 && first.note == "After lunch?")
            let days = try #require(meeting.proposals.last)
            #expect(days.allDay && days.startDay == "2026-11-21" && days.endDay == "2026-11-22" && days.occurrence == nil)
            #expect(meeting.canForward && meeting.forwardNote && !meeting.canPropose && meeting.ownProposal == nil)

            let invited = try decode(CalendarEventRow.self, """
                {"id":"e2","calendar":"k1","start":"2026-11-20T09:00:00Z","end":"2026-11-20T10:00:00Z","invitation":true,
                 "own_proposal":{"start":"2026-11-20T13:00:00Z","end":"2026-11-20T14:00:00Z","declined":true},
                 "can_propose":true}
                """)
            #expect(invited.canPropose && !invited.canForward && invited.proposals.isEmpty)
            #expect(invited.ownProposal?.declined == true && invited.ownProposal?.guest == nil)

            let counter = try decode(MailInvitation.self, """
                {"method":"counter","shown":true,"reply":{"email":"maja@example.org","response":"tentative"},
                 "proposal":{"guest":"maja@example.org","start":"2026-11-20T13:00:00Z","end":"2026-11-20T14:00:00Z",
                             "note":"Later?"}}
                """)
            #expect(counter.method == .counter && counter.replyEmail == "maja@example.org")
            #expect(counter.proposal?.guest == "maja@example.org" && counter.proposal?.note == "Later?")
            try #expect(decode(MailInvitation.self, #"{"method":"counter","shown":true}"#).proposal == nil)
            let declined = try decode(MailInvitation.self, #"{"method":"declinecounter","shown":true,"reply":{"email":"bo@example.org"}}"#)
            #expect(declined.method == .declinecounter && declined.proposal == nil)

            await engine.setScript { request, _ in
                switch request.command {
                case "calendar.accept_proposal":
                    [ScriptedEngine.result(.object(["event": .object([
                        "id": .string("e1"), "calendar": .string("k1"), "start": .string("2026-11-20T13:00:00Z"),
                        "end": .string("2026-11-20T14:00:00Z")
                    ])]))]
                case "calendar.forward":
                    [ScriptedEngine.result(.object(["event": .object(["id": .string("e1"), "calendar": .string("k1")])]))]
                default:
                    [ScriptedEngine.result(.object(["id": .string("e1"), "response": .string("tentative"), "sent": .bool(true)]))]
                }
            }
            let before = await engine.commands.count
            let start = Date(timeIntervalSince1970: 1_795_179_600)
            try await client.propose(
                "e1", occurrence: "20261120T090000Z", start: start, end: start.addingTimeInterval(3_600),
                answer: .decline, comment: "Later?")
            try await client.propose("e1", start: start, end: start.addingTimeInterval(86_400), allDay: true, answer: .tentative)
            let moved = try await client.acceptProposal("e1", occurrence: "20261120T090000Z", guest: "maja@example.org")
            try await client.declineProposal("e1", guest: "bo@example.org")
            try await client.forward("e1", to: ["cy@example.org", "dee@example.org"], comment: "FYI")
            #expect(moved?.start == start)
            #expect(await sent(since: before).map { [$0.command: $0.params] } == [
                ["calendar.propose": [
                    "id": "e1", "occurrence": "20261120T090000Z", "start": "2026-11-20T13:00:00Z",
                    "end": "2026-11-20T14:00:00Z", "answer": "decline", "comment": "Later?"
                ]],
                ["calendar.propose": ["id": "e1", "start": "2026-11-20", "end": "2026-11-21", "answer": "tentative"]],
                ["calendar.accept_proposal": ["id": "e1", "occurrence": "20261120T090000Z", "guest": "maja@example.org"]],
                ["calendar.decline_proposal": ["id": "e1", "guest": "bo@example.org"]],
                ["calendar.forward": ["id": "e1", "to": "cy@example.org, dee@example.org", "comment": "FYI"]]
            ])
        }
    }

    @Test(.scenario) func aNewerAppAgainstAnOlderDaemon() async throws {
        try await step("a thread is asked for whole before opened was taken") {
            let engine = try await olderDaemon(without: ["mail.thread": ["opened"]]) { _ in
                .object(["messages": .array([rowJSON("m1"), rowJSON("m2")])])
            }
            let client = try await started(engine, contract: false)
            let rows = try await client.thread("t1", opened: "m1")
            #expect(rows.map(\.id) == ["m1", "m2"])
            #expect(await engine.commands.filter { $0.command == "mail.thread" }.map(\.params) == [["thread": "t1"]])
        }

        try await step("a search is asked in the search language, a person's mail once per address and direction") {
            let engine = try await olderDaemon(without: ["mail.search": structuredSearch, "mail.files": structuredSearch]) {
                request in
                let query = request.params["query"] ?? ""
                if request.command == "mail.files" {
                    let file = JSONValue.object([
                        "message": rowJSON("m1"), "index": .number(0), "name": .string("a.pdf"),
                        "type": .string("application/pdf"), "size": .number(3)
                    ])
                    return .object(["files": .array(query.hasPrefix("from:") ? [file] : [])])
                }
                if query.hasPrefix("budget") { return .object(["messages": .array([rowJSON("m1")])]) }
                let rows = query.hasPrefix("from:\"bo@") ? [rowJSON("m1", date: "2026-11-02T09:00:00Z")]
                    : query.hasPrefix("to:\"bo@") ? [rowJSON("m2", date: "2026-11-03T09:00:00Z"), rowJSON("m1")]
                    : [rowJSON("m3", date: "2026-11-01T09:00:00Z")]
                return .object(["messages": .array(rows)])
            }
            let client = try await started(engine, contract: false)
            let ask = MailSearchAsk(
                text: "budget 10:30 -draft", unread: true, attachment: true,
                before: Date(timeIntervalSince1970: 1_793_000_000))
            let page = try await client.search(ask, limit: 20, server: true)
            #expect(page.rows.map(\.id) == ["m1"])
            _ = try await client.files(ask, limit: 5)
            let asked = await engine.commands.filter { $0.command != "commands" }
            #expect(asked.map(\.params) == [
                ["query": "budget \"10:30\" \"-draft\" is:unread has:attachment before:2026-10-26", "limit": "20", "server": "yes"],
                ["query": "budget \"10:30\" \"-draft\" is:unread has:attachment before:2026-10-26", "limit": "5"]
            ])

            // The search language has no "or": a person's mail is asked once per address and direction,
            // and what each finds is put together newest first, each message once, up to the limit.
            let people = try await client.search(MailSearchAsk(text: "plan", people: ["bo@example.org", "eva@example.org"]), limit: 2)
            #expect(people.rows.map(\.id) == ["m2", "m1"])
            #expect(people.next == nil)
            let queries = await engine.commands.filter { $0.command == "mail.search" }.compactMap { $0.params["query"] }
                .filter { $0.contains("plan") }
            #expect(Set(queries) == [
                "from:\"bo@example.org\" plan", "to:\"bo@example.org\" plan",
                "from:\"eva@example.org\" plan", "to:\"eva@example.org\" plan"
            ])
            let files = try await client.files(MailSearchAsk(people: ["bo@example.org"], direction: .from))
            #expect(files.map(\.name) == ["a.pdf"])
        }

        try await step("a formatted message is accepted, and a search for no is asked or refused") {
            let engine = try await olderDaemon(without: ["mail.search": structuredSearch, "mail.files": structuredSearch]) {
                request in
                switch request.command {
                case "mail.files": .object(["files": .array([])])
                case "mail.write": .object(["draft": .string("m9"), "sent": .bool(false)])
                default: .object(["messages": .array([])])
                }
            }
            let client = try await started(engine, contract: false)
            let answer = try await client.write(WriteRequest(
                kind: .new, to: [MailAddress(email: "bo@example.org")], html: "<p>Hej <b>Bo</b></p>", send: true))
            #expect(answer.draft == "m9")
            let sent = try #require(await engine.commands.last(where: { $0.command == "mail.write" }))
            #expect(sent.params["html"] == "<p>Hej <b>Bo</b></p>")
            #expect(sent.params["text"] == nil)

            _ = try await client.search(MailSearchAsk(text: "plan", unread: false))
            #expect(await engine.commands.filter { $0.command == "mail.search" }.map(\.params) == [["query": "plan is:read"]])
            for ask in [MailSearchAsk(text: "plan", flagged: false), MailSearchAsk(text: "plan", attachment: false)] {
                await #expect { _ = try await client.search(ask) } throws: { refused($0) }
                await #expect { _ = try await client.files(ask) } throws: { refused($0) }
            }
            #expect(await engine.commands.filter { $0.command == "mail.search" }.count == 1)
            #expect(await engine.commands.filter { $0.command == "mail.files" }.isEmpty)
        }

        try await step("a chosen rule is not saved without rule_parts, a rule kept as it came still goes as text") {
            let engine = try await olderDaemon(
                without: ["calendar.save": ["rule_parts"], "calendar.rule_check": ["rule_parts"]]
            ) { _ in .object(["id": .string("e9")]) }
            let client = try await started(engine, contract: false)
            let start = EditTime.day(year: 2026, month: 11, day: 20)
            let chosen = EventSave(
                calendar: "k1", title: "Planning", start: start, end: start, ruleParts: RecurrenceRule(freq: .weekly))
            await #expect(throws: ClientError.self) { try await client.save(chosen) }
            try #expect(await client.ruleHolds(calendar: "k1", rule: RecurrenceRule(freq: .weekly), start: start))
            let kept = EventSave(calendar: "k1", title: "Planning", start: start, end: start, rule: "FREQ=DAILY")
            try #expect(await client.save(kept) == "e9")
            let asked = await engine.commands.filter { $0.command != "commands" }
            #expect(asked.map(\.command) == ["calendar.save"])
            #expect(asked.first?.params["rule"] == "FREQ=DAILY")
        }
    }
}
