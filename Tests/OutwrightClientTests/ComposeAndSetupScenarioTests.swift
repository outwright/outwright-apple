// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

private func item(_ kind: String, _ label: String) -> JSONValue {
    .object(["kind": .string(kind), "label": .string(label)])
}

private func wording(_ en: String, _ sv: String) -> JSONValue {
    .object(["en": .string(en), "sv": .string(sv)])
}

/// A setup question as the engine puts it: kind setup, its report the question.
private func setupAsk(_ id: String, _ report: [String: JSONValue]) -> JSONValue {
    .object([
        "id": .string(id), "kind": .string("setup"), "text": .string("…"),
        "options": .array([.string("use"), .string("keep"), .string("cancel")]), "report": .object(report)
    ])
}

/// What an asker was asked, from another task.
private final class Asked: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var questions: [SetupQuestion] = []
    nonisolated(unsafe) private var steps: [SetupStep] = []
    func add(_ question: SetupQuestion) { lock.withLock { questions.append(question) } }
    func add(_ step: SetupStep) { lock.withLock { steps.append(step) } }
    var all: [SetupQuestion] { lock.withLock { questions } }
    var allSteps: [SetupStep] { lock.withLock { steps } }
}

/// The message as it is written and the setup as it is moved between devices, through the engine.
@Suite struct ComposeAndSetupScenarioTests {
    @Test(.scenario) func writingAndMovingASetup() async throws {
        let engine = ScriptedEngine()
        let client = try await started(engine)
        func sent(since before: Int) async -> [CommandRequest] { Array(await engine.commands.dropFirst(before)) }

        try await step("a compose start reads, what it lacks is nothing and an unknown protection is none") {
            await engine.setScript { _, _ in
                [ScriptedEngine.result(.object([
                    "account": .string("a1"), "to": .array([.object(["name": .string("Bo"), "email": .string("bo@example.org")])]),
                    "subject": .string("Sv: Hej"), "text": .string("\n\nA\n"), "html": .string(""), "signature": .string("A"),
                    "quote": .object(["header": .array([.string("Från: Bo")]), "text": .string("Hej")]),
                    "files": .array([.object(["index": .number(2), "name": .string("a.pdf"), "type": .string("application/pdf"), "size": .number(4)])]),
                    "left_out": .number(-3), "reply": .bool(true), "protect": .string("both"), "original": .string("sideways")
                ]))]
            }
            let before = await engine.commands.count
            let start = try await client.compose(.reply, id: "m1")
            #expect(await sent(since: before) == [CommandRequest(command: "mail.compose", params: ["kind": "reply", "id": "m1"])])
            #expect(start.to == [MailAddress(name: "Bo", email: "bo@example.org")])
            #expect(start.html == nil)
            #expect(start.quote?.header == ["Från: Bo"])
            #expect(start.files == [ComposeFile(index: 2, name: "a.pdf", type: "application/pdf", size: 4)])
            #expect(start.leftOut == 0 && start.reply && start.protect == .both && start.original == nil)
            #expect(start.cc.isEmpty && !start.calendar && !start.unquoted)
        }

        try await step("a start reads the signature's HTML and whether pictures may show, an older daemon says neither") {
            let answers: [JSONValue] = [
                .object([
                    "account": .string("a1"), "subject": .string(""), "text": .string("\n\nA"), "signature": .string("A"),
                    "html": .string("<div><br></div><div id=\"Signature\"><div>A</div></div>"),
                    "signature_html": .string("<div>A</div>"), "remote_pictures": .bool(true), "files": .array([])
                ]),
                .object(["account": .string("a1"), "subject": .string(""), "text": .string("\n\nA"), "signature": .string("A"), "files": .array([])])
            ]
            let calls = Mutex(0)
            await engine.setScript { _, _ in
                let n = calls.withLock { count in
                    count += 1
                    return count
                }
                return [ScriptedEngine.result(answers[min(n, answers.count) - 1])]
            }
            let start = try await client.compose(.new)
            #expect(start.signatureHTML == "<div>A</div>")
            #expect(start.remotePictures)
            #expect(start.html == "<div><br></div><div id=\"Signature\"><div>A</div></div>")
            let older = try await client.compose(.new)
            #expect(older.signatureHTML.isEmpty)
            #expect(!older.remotePictures)
        }

        try await step("a formatted message goes as HTML, a write is the message whole with the owner's yes") {
            let chosen = Mutex<[Bool]>([])
            await engine.setScript { _, yes in
                chosen.withLock { $0.append(yes) }
                return [ScriptedEngine.result(.object(["draft": .string("m9"), "sent": .bool(true)]))]
            }
            _ = try await client.write(WriteRequest(
                kind: .new, to: [MailAddress(email: "bo@example.org")], subject: "Hej", text: "Hej Bo",
                html: "<p>Hej <b>Bo</b></p>"))
            let formatted = try #require(await engine.commands.last(where: { $0.command == "mail.write" })?.params)
            #expect(formatted["html"] == "<p>Hej <b>Bo</b></p>")
            #expect(formatted["text"] == nil && formatted["document"] == nil)

            let answer = try await client.write(
                WriteRequest(
                    kind: .draft, id: "m9", account: "a1",
                    to: [MailAddress(name: "Ek, \"Bo\"", email: "bo@example.org"), MailAddress(email: "eva@example.org")],
                    subject: "Hej", text: "Text", send: true, protect: .sign),
                chosen: true)
            #expect(answer == WriteAnswer(draft: "m9", sent: true))
            let params = try #require(await engine.commands.last(where: { $0.command == "mail.write" })?.params)
            #expect(params == [
                "kind": "draft", "id": "m9", "account": "a1", "whole": "yes", "send": "yes",
                "to": "\"Ek, Bo\" <bo@example.org>, eva@example.org", "cc": "", "bcc": "", "subject": "Hej",
                "text": "Text", "protect": "sign"
            ])
            #expect(chosen.withLock { $0 } == [false, true])
        }

        try await step("files over the inline limit go by upload, piece by piece, and pending changes read") {
            await engine.setScript { request, _ in
                switch request.command {
                case "transfer.upload":
                    return [ScriptedEngine.uploaded(request, token: "u\(request.params["size"] ?? "")")]
                case "mail.pending":
                    return [ScriptedEngine.result(.object(["pending": .array([
                        .object(["id": .string("p1"), "account": .string("a1"), "kind": .string("send"), "message": .string("m4"),
                            "attempts": .number(2), "code": .string("server_failed")]),
                        .object(["id": .string("p2"), "account": .string("a1"), "kind": .string("folderCreate"), "attempts": .number(0)])
                    ])]))]
                default:
                    return [ScriptedEngine.result(.object(["draft": .string("m1"), "sent": .bool(false)]))]
                }
            }
            let before = await engine.commands.count
            let small = OutgoingFile(name: "a.txt", type: "text/plain", data: Data("hej".utf8))
            _ = try await client.write(WriteRequest(kind: .new, files: [small]))
            let inline = try #require(await engine.commands.last?.params["attachments"])
            #expect(inline.contains(Data("hej".utf8).base64EncodedString()))
            #expect(await sent(since: before).count == 1)

            // Together over the inline limit, the file goes by upload first: the limit is the product's,
            // here crossed by ten bytes.
            let size = (1 << 20) + 10
            let big = OutgoingFile(name: "b.bin", type: "application/octet-stream", data: Data(count: size))
            _ = try await client.write(WriteRequest(kind: .new, files: [big]))
            let uploads = await sent(since: before).filter { $0.command == "transfer.upload" }
            #expect(uploads.map { $0.params["offset"] } == ["0", "524288", "1048576"])
            #expect(uploads.first?.params["size"] == String(size))
            #expect(uploads.dropFirst().allSatisfy { $0.params["upload"] == "u\(size)" })
            let named = try #require(await engine.commands.last?.params["attachments"])
            #expect(named.contains("\"upload\":\"u\(size)\"") && !named.contains("\"data\""))

            let pending = try await client.pending(account: "a1")
            #expect(pending.map(\.isSend) == [true, false])
            #expect(pending.first == PendingChange(id: "p1", account: "a1", kind: "send", message: "m4", attempts: 2, code: "server_failed"))
            #expect(await engine.commands.last == CommandRequest(command: "mail.pending", params: ["account": "a1"]))
        }

        try await step("a setup's items are what it would carry, a kind of a newer engine reads as a part") {
            await engine.setScript { _, _ in
                [ScriptedEngine.result(.object(["items": .array([item("account", "pat@example.org"), item("newKind", "x")])]))]
            }
            let before = await engine.commands.count
            try #expect(await client.setupItems() == [
                SetupItem(kind: .account, label: "pat@example.org"), SetupItem(kind: .part, label: "x")
            ])
            #expect(await sent(since: before).map(\.command) == ["setup.items"])
        }

        try await step("the export reads the file whole through its download, one that stops giving is refused") {
            let file = Data((0..<10).map { UInt8($0) })
            await engine.setScript { request, _ in
                switch request.command {
                case "setup.export":
                    return [ScriptedEngine.result(.object([
                        "download": .string("d1"), "size": .number(10), "items": .array([item("account", "pat@example.org")])
                    ]))]
                case "transfer.download":
                    let offset = Int(request.params["offset"] ?? "") ?? -1
                    let piece = file.dropFirst(offset).prefix(4)
                    return [ScriptedEngine.result(.object([
                        "data": .string(Data(piece).base64EncodedString()), "offset": .number(Double(offset)), "size": .number(10)
                    ]))]
                default: return [ScriptedEngine.error("unknown_command")]
                }
            }
            let before = await engine.commands.count
            let made = try await client.exportSetup(passphrase: "my sister bakes bread every sunday in Lund")
            #expect(made.file == file)
            #expect(made.items == [SetupItem(kind: .account, label: "pat@example.org")])
            #expect(await sent(since: before) == [
                CommandRequest(command: "setup.export", params: ["passphrase": "my sister bakes bread every sunday in Lund"]),
                CommandRequest(command: "transfer.download", params: ["download": "d1", "offset": "0"]),
                CommandRequest(command: "transfer.download", params: ["download": "d1", "offset": "4"]),
                CommandRequest(command: "transfer.download", params: ["download": "d1", "offset": "8"])
            ])

            await engine.setScript { request, _ in
                request.command == "setup.export"
                    ? [ScriptedEngine.result(.object(["download": .string("d1"), "size": .number(10)]))]
                    : [ScriptedEngine.result(.object(["data": .string(""), "size": .number(10)]))]
            }
            await #expect(throws: ClientError.malformed) {
                _ = try await client.exportSetup(passphrase: "my sister bakes bread every sunday in Lund")
            }
        }

        try await step("a small file is imported whole, a large one in pieces") {
            await engine.setScript { request, _ in
                switch request.command {
                case "transfer.upload":
                    return [ScriptedEngine.uploaded(request, token: "u1")]
                default:
                    return [ScriptedEngine.result(.object(["added": .array([item("account", "pat@example.org")])]))]
                }
            }
            let before = await engine.commands.count
            let small = Data(repeating: 7, count: 100)
            let report = try await client.importSetup(small, passphrase: "six words", ask: { _ in .cancel })
            #expect(report.added == [SetupItem(kind: .account, label: "pat@example.org")] && report.changedAnything)
            #expect(await sent(since: before) == [
                CommandRequest(command: "setup.import", params: ["data": small.base64EncodedString(), "passphrase": "six words"])
            ])
            let large = Data(repeating: 9, count: 524_288 + 10)
            _ = try await client.importSetup(large, passphrase: "six words", ask: { _ in .cancel })
            let commands = await sent(since: before).dropFirst()
            #expect(commands.map(\.command) == ["transfer.upload", "transfer.upload", "setup.import"])
            #expect(commands.first?.params["size"] == "524298" && commands.first?.params["upload"] == nil)
            #expect(commands.dropFirst().first?.params["upload"] == "u1")
            #expect(commands.dropFirst().first?.params["offset"] == "524288")
            #expect(commands.last?.params == ["upload": "u1", "passphrase": "six words"])
        }

        try await step("the setup's questions go to the given asker, the answers reach the engine, one that does not read is stopped") {
            let asked = Asked()
            await engine.setSessionScript { _, _, session in
                let list = await engine.ask(
                    setupAsk("q1", [
                        "kind": .string("list"), "source": .string("file"), "device": .string("Old phone"),
                        "created": .string("2026-11-20T10:00:00Z"), "items": .array([item("account", "pat@example.org")]),
                        "leftOff": .array([.string("bo@example.org")]), "notInThisBuild": .array([.string("Future")]),
                        "title": wording("Import", "Läs in"), "text": wording("t", "t"), "use": wording("Import", "Läs in"),
                        "keep": wording("", "")
                    ]), session: session)
                let difference = await engine.ask(
                    setupAsk("q2", [
                        "kind": .string("servers"), "source": .string("file"), "part": .string("accounts"),
                        "id": .string("servers:pat"), "account": .string("pat@example.org"), "here": .string("imap.here"),
                        "there": .string("imap.there"), "title": wording("Different on this device", "Annorlunda"),
                        "text": wording("The server details differ.", "Serveruppgifterna skiljer sig."),
                        "use": wording("Use them", "Använd"), "keep": wording("Keep this one", "Behåll")
                    ]), session: session)
                let unreadable = await engine.ask(setupAsk("q3", ["kind": .number(3)]), session: session)
                return [ScriptedEngine.result(.object(["keptHere": .array([item("ownKey", "pat@example.org (0A1B2C3D)")])])),
                        ScriptedEngine.error("x", payload: .array([list, difference, unreadable]))].dropLast()
                    + []
            }
            // The answers come back as the engine's report; the first script answers with the report.
            let report = try await client.importSetup(Data([1]), passphrase: "p") { question in
                asked.add(question)
                return question.kind == .list ? .use(leavingOff: ["Pat@example.org"]) : .keep
            }
            #expect(report.keptHere == [SetupItem(kind: .ownKey, label: "pat@example.org (0A1B2C3D)")])
            let questions = asked.all
            #expect(questions.count == 2, "a question that does not read is stopped, never asked")
            let list = try #require(questions.first)
            #expect(list.kind == .list && list.source == .file && list.device == "Old phone")
            #expect(list.created == Date(timeIntervalSince1970: 1_795_168_800))
            #expect(list.items == [SetupItem(kind: .account, label: "pat@example.org")])
            #expect(list.leftOff == ["bo@example.org"] && list.notInThisBuild == ["Future"])
            let difference = try #require(questions.last)
            #expect(difference.kind == .servers && difference.account == "pat@example.org")
            #expect(difference.differenceID == "servers:pat" && difference.here == "imap.here")
            #expect(difference.text == SetupWording(english: "The server details differ.", swedish: "Serveruppgifterna skiljer sig."))
            #expect(difference.use.english == "Use them" && difference.keep.swedish == "Behåll")

            // What reached the engine: the answers as the protocol carries them.
            await engine.setSessionScript { _, _, session in
                let first = await engine.ask(setupAsk("q1", ["kind": .string("list")]), session: session)
                let second = await engine.ask(setupAsk("q2", ["kind": .string("signature")]), session: session)
                let third = await engine.ask(setupAsk("q3", ["kind": .number(3)]), session: session)
                return [ScriptedEngine.error("x", payload: .array([first, second, third]))]
            }
            do throws(ClientError) {
                _ = try await client.importSetup(Data([1]), passphrase: "p") { question in
                    question.kind == .list ? .use(leavingOff: ["Pat@example.org"]) : .keep
                }
                Issue.record("no failure")
            } catch {
                guard case .engine(_, _, let payload) = error else { throw error }
                #expect(payload == .array([
                    .object(["text": .string("use"), "leave_off": .array([.string("Pat@example.org")])]),
                    .object(["text": .string("keep")]),
                    .object(["text": .string("cancel")])
                ]))
            }
        }

        try await step("a move shows its code and steps live, and a failure says why") {
            let seen = Asked()
            await engine.setSessionScript { request, _, session in
                await engine.emit(ScriptedEngine.progress("Looking for the other device"), session: session)
                await engine.emit(
                    ScriptedEngine.progress("Scan", payload: .object(["pairing_code": .string("OWSETUP:abc")])), session: session)
                try? await waitUntilAsync("the client seeing the code") { !seen.allSteps.isEmpty }
                await engine.emit(ScriptedEngine.progress("c", payload: .object(["step": .string("connected")])), session: session)
                await engine.emit(
                    ScriptedEngine.progress("f", payload: .object(["step": .string("finding"), "device": .string("Mac")])),
                    session: session)
                await engine.emit(ScriptedEngine.progress("s", payload: .object(["step": .string("sent")])), session: session)
                await engine.emit(ScriptedEngine.progress("n", payload: .object(["step": .string("newer")])), session: session)
                if request.command == "setup.send" {
                    return [ScriptedEngine.result(.object(["sent": .bool(true), "device": .string("New phone"), "restored": .bool(true)]))]
                }
                return [ScriptedEngine.result(.object([
                    "sent": .bool(false), "device": .string("Old phone"),
                    "report": .object(["added": .array([item("account", "pat@example.org")])])
                ]))]
            }
            let before = await engine.commands.count
            let received = try await client.pairSetup(step: { seen.add($0) }, ask: { _ in .cancel })
            #expect(seen.allSteps == [.code("OWSETUP:abc"), .connected, .finding(device: "Mac"), .sent])
            #expect(received.sent == false && received.device == "Old phone")
            #expect(received.report?.added == [SetupItem(kind: .account, label: "pat@example.org")])
            let sentSetup = try await client.sendSetup(code: "OWSETUP:xyz", step: { _ in }, ask: { _ in .cancel })
            #expect(sentSetup.sent && sentSetup.restored && sentSetup.device == "New phone")
            #expect(await sent(since: before) == [
                CommandRequest(command: "setup.pair"), CommandRequest(command: "setup.send", params: ["code": "OWSETUP:xyz"])
            ])

            await engine.setScript { request, _ in
                switch request.command {
                case "setup.import":
                    [ScriptedEngine.error("setup.import_failed", "", payload: .object(["failure": .string("wrongPassphrase")]))]
                case "setup.pair": [ScriptedEngine.error("too_large", "")]
                default: [ScriptedEngine.error("setup.send_failed", "", payload: .object(["failure": .string("newer")]))]
                }
            }
            do throws(ClientError) {
                _ = try await client.importSetup(Data([1]), passphrase: "p", ask: { _ in .cancel })
                Issue.record("no failure")
            } catch {
                #expect(error.setupFailure == .wrongPassphrase)
            }
            do throws(ClientError) {
                _ = try await client.pairSetup(step: { _ in }, ask: { _ in .cancel })
                Issue.record("no failure")
            } catch {
                #expect(error.setupFailure == .tooLarge)
            }
            do throws(ClientError) {
                _ = try await client.sendSetup(step: { _ in }, ask: { _ in .cancel })
                Issue.record("no failure")
            } catch {
                #expect(error.setupFailure == nil, "a failure of a newer engine is none this client tells apart")
            }
        }

        try await step("an ask of another kind during a move reaches its own answerer, and is refused without one") {
            let answered = Notes()
            await engine.setSessionScript { _, _, session in
                for ask in [
                    JSONValue.object([
                        "id": .string("p1"), "kind": .string("presence"), "text": .string(""),
                        "report": .object(["op": .string("key")])
                    ]),
                    setupAsk("q1", ["kind": .string("list")])
                ] {
                    let answer = await engine.ask(ask, session: session)
                    answered.add(answer["text"]?.string ?? "refused")
                }
                return [ScriptedEngine.result(.object(["sent": .bool(true)]))]
            }
            let others: EngineClient.AskHandler = { ask in
                ask.kind == "presence" ? EngineAnswer(text: "key") : nil
            }
            _ = try await client.pairSetup(step: { _ in }, ask: { _ in .keep }, others: others)
            _ = try await client.sendSetup(step: { _ in }, ask: { _ in .keep }, others: others)
            _ = try await client.pairSetup(step: { _ in }, ask: { _ in .keep })
            #expect(answered.all == ["key", "keep", "key", "keep", "refused", "keep"])
        }

        try await step("the handover import is one command and answers nothing, the registry goes whole or in pieces") {
            let answered = Notes()
            await engine.setSessionScript { request, _, session in
                if request.command == "push.import_registry" {
                    return [ScriptedEngine.result(.object(["registrations": .number(2), "issued": .number(1), "skipped": .number(0)]))]
                }
                if request.command == "transfer.upload" {
                    return [ScriptedEngine.uploaded(request, token: "u1")]
                }
                let answer = await engine.ask(setupAsk("q1", ["kind": .string("list")]), session: session)
                answered.add(answer["text"]?.string ?? "")
                return [ScriptedEngine.result(.object(["added": .array([item("account", "pat@example.org")])]))]
            }
            let before = await engine.commands.count
            let report = try await client.importSetupHandover(Data([1, 2]), passphrase: "six words")
            #expect(report.added == [SetupItem(kind: .account, label: "pat@example.org")])
            #expect(await sent(since: before) == [
                CommandRequest(
                    command: "setup.import",
                    params: ["data": Data([1, 2]).base64EncodedString(), "passphrase": "six words", "handover": "yes"])
            ])
            #expect(answered.all == ["cancel"])

            let whole = try await client.importPushRegistry(Data("{}".utf8))
            #expect(whole == PushRegistryImported(registrations: 2, issued: 1, skipped: 0))
            #expect(await engine.commands.last == CommandRequest(
                command: "push.import_registry", params: ["data": Data("{}".utf8).base64EncodedString()]))
            _ = try await client.importPushRegistry(Data(repeating: 1, count: 524_288 + 1))
            #expect(await sent(since: before).suffix(3).map(\.command) == ["transfer.upload", "transfer.upload", "push.import_registry"])
            #expect(await engine.commands.last?.params == ["upload": "u1"])
        }

        try await step("a calendar is found by its address and a sender is sorted by address") {
            await engine.setScript { request, _ in
                if request.command == "mail.focus" { return [ScriptedEngine.result(.object(["moved": .number(2)]))] }
                return request.params["href"] == "/cal/work/"
                    ? [ScriptedEngine.result(.object(["calendar": .string("k7")]))]
                    : [ScriptedEngine.error("not_found")]
            }
            let before = await engine.commands.count
            try #expect(await client.findCalendar(account: "a1", href: "/cal/work/") == "k7")
            try #expect(await client.findCalendar(account: nil, href: "subscription:X") == nil)
            try #expect(await client.focus(senderAddress: "kim@example.org", to: .other) == 2)
            #expect(await sent(since: before) == [
                CommandRequest(command: "calendar.find", params: ["account": "a1", "href": "/cal/work/"]),
                CommandRequest(command: "calendar.find", params: ["href": "subscription:X"]),
                CommandRequest(command: "mail.focus", params: ["sender": "kim@example.org", "to": "other"])
            ])
        }
    }
}
