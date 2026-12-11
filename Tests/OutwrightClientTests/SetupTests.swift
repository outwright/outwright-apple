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

private final class Answered: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var answers: [String] = []
    func add(_ answer: String) { lock.withLock { answers.append(answer) } }
    var all: [String] { lock.withLock { answers } }
}

@Suite struct SetupClientTests {
    @Test func itemsAreWhatASetupWouldCarry() async throws {
        let engine = ScriptedEngine { _, _ in
            [ScriptedEngine.result(.object(["items": .array([item("account", "pat@example.org"), item("newKind", "x")])]))]
        }
        let client = try await started(engine)
        // A kind of a newer engine reads as a part, shown by its label.
        #expect(try await client.setupItems() == [
            SetupItem(kind: .account, label: "pat@example.org"), SetupItem(kind: .part, label: "x")
        ])
        #expect(await engine.commands.map(\.command) == ["setup.items"])
    }

    @Test func exportReadsTheFileWholeThroughItsDownload() async throws {
        let file = Data((0..<10).map { UInt8($0) })
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "setup.export":
                return [ScriptedEngine.result(.object([
                    "download": .string("d1"), "size": .number(10), "passphrase": .string("one-two-three-four-five-six"),
                    "items": .array([item("account", "pat@example.org")])
                ]))]
            case "transfer.download":
                let offset = Int(request.params["offset"] ?? "") ?? -1
                let piece = file.dropFirst(offset).prefix(4)
                return [ScriptedEngine.result(.object([
                    "data": .string(Data(piece).base64EncodedString()), "offset": .number(Double(offset)),
                    "size": .number(10)
                ]))]
            default: return [ScriptedEngine.error("unknown_command")]
            }
        }
        let client = try await started(engine)
        let made = try await client.exportSetup()
        #expect(made.file == file)
        #expect(made.passphrase == "one-two-three-four-five-six")
        #expect(made.items == [SetupItem(kind: .account, label: "pat@example.org")])
        #expect(await engine.commands == [
            CommandRequest(command: "setup.export"),
            CommandRequest(command: "transfer.download", params: ["download": "d1", "offset": "0"]),
            CommandRequest(command: "transfer.download", params: ["download": "d1", "offset": "4"]),
            CommandRequest(command: "transfer.download", params: ["download": "d1", "offset": "8"])
        ])
    }

    @Test func aDownloadThatStopsGivingIsRefused() async throws {
        let engine = ScriptedEngine { request, _ in
            request.command == "setup.export"
                ? [ScriptedEngine.result(.object(["download": .string("d1"), "size": .number(10)]))]
                : [ScriptedEngine.result(.object(["data": .string(""), "size": .number(10)]))]
        }
        let client = try await started(engine)
        await #expect(throws: ClientError.malformed) { _ = try await client.exportSetup() }
    }

    @Test func aSmallFileGoesWholeAndALargeOneInPieces() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "transfer.upload":
                let received = (Int(request.params["offset"] ?? "0") ?? 0)
                    + (Data(base64Encoded: request.params["data"] ?? "")?.count ?? 0)
                return [ScriptedEngine.result(.object(["upload": .string("u1"), "received": .number(Double(received))]))]
            default:
                return [ScriptedEngine.result(.object(["added": .array([item("account", "pat@example.org")])]))]
            }
        }
        let client = try await started(engine)
        let small = Data(repeating: 7, count: 100)
        let report = try await client.importSetup(small, passphrase: "six words", ask: { _ in .cancel })
        #expect(report.added == [SetupItem(kind: .account, label: "pat@example.org")])
        #expect(report.changedAnything)
        #expect(await engine.commands == [
            CommandRequest(command: "setup.import", params: ["data": small.base64EncodedString(), "passphrase": "six words"])
        ])

        let large = Data(repeating: 9, count: 524_288 + 10)
        _ = try await client.importSetup(large, passphrase: "six words", ask: { _ in .cancel })
        let commands = await engine.commands.dropFirst()
        #expect(commands.map(\.command) == ["transfer.upload", "transfer.upload", "setup.import"])
        #expect(commands.first?.params["size"] == "524298")
        #expect(commands.first?.params["upload"] == nil)
        #expect(commands.dropFirst().first?.params["upload"] == "u1")
        #expect(commands.dropFirst().first?.params["offset"] == "524288")
        #expect(commands.last?.params == ["upload": "u1", "passphrase": "six words"])
    }

    @Test func theQuestionsGoToTheGivenAskerAndTheAnswersBack() async throws {
        let engine = ScriptedEngine()
        let answers = Asked()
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
            _ = (list, difference)
            return [ScriptedEngine.result(.object(["replaced": .array([])]))]
        }
        let client = try await started(engine)
        _ = try await client.importSetup(Data([1]), passphrase: "p") { question in
            answers.add(question)
            return question.kind == .list ? .use(leavingOff: ["pat@example.org"]) : .keep
        }
        let asked = answers.all
        #expect(asked.count == 2)
        let list = try #require(asked.first)
        #expect(list.kind == .list)
        #expect(list.source == .file)
        #expect(list.device == "Old phone")
        #expect(list.created == Date(timeIntervalSince1970: 1_795_168_800))
        #expect(list.items == [SetupItem(kind: .account, label: "pat@example.org")])
        #expect(list.leftOff == ["bo@example.org"])
        #expect(list.notInThisBuild == ["Future"])
        let difference = try #require(asked.last)
        #expect(difference.kind == .servers)
        #expect(difference.account == "pat@example.org")
        #expect(difference.differenceID == "servers:pat")
        #expect(difference.text == SetupWording(english: "The server details differ.", swedish: "Serveruppgifterna skiljer sig."))
        #expect(difference.use.english == "Use them")
        #expect(difference.keep.swedish == "Behåll")
        #expect(difference.here == "imap.here")
    }

    @Test func theReportSaysWhatIsOnlyHere() async throws {
        let engine = ScriptedEngine()
        await engine.setSessionScript { _, _, _ in
            [ScriptedEngine.result(.object(["keptHere": .array([item("ownKey", "pat@example.org (0A1B2C3D)")])]))]
        }
        let client = try await started(engine)
        let report = try await client.importSetup(Data([1]), passphrase: "p") { _ in .keep }
        #expect(report.keptHere == [SetupItem(kind: .ownKey, label: "pat@example.org (0A1B2C3D)")])
    }

    @Test func theAnswersReachTheEngine() async throws {
        let engine = ScriptedEngine()
        await engine.setSessionScript { _, _, session in
            let list = await engine.ask(setupAsk("q1", ["kind": .string("list")]), session: session)
            let difference = await engine.ask(setupAsk("q2", ["kind": .string("signature")]), session: session)
            let unreadable = await engine.ask(setupAsk("q3", ["kind": .number(3)]), session: session)
            return [ScriptedEngine.error("x", payload: .array([list, difference, unreadable]))]
        }
        let client = try await started(engine)
        do {
            _ = try await client.importSetup(Data([1]), passphrase: "p") { question in
                question.kind == .list ? .use(leavingOff: ["Pat@example.org"]) : .keep
            }
        } catch {
            guard case .engine(_, _, let payload) = error else { throw error }
            #expect(payload == .array([
                .object(["text": .string("use"), "leave_off": .array([.string("Pat@example.org")])]),
                .object(["text": .string("keep")]),
                // A question that does not read is stopped, never parked.
                .object(["text": .string("cancel")])
            ]))
        }
    }

    @Test func aMoveShowsItsCodeAndStepsLive() async throws {
        let engine = ScriptedEngine()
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
        let client = try await started(engine)
        let received = try await client.pairSetup(step: { seen.add($0) }, ask: { _ in .cancel })
        #expect(seen.allSteps == [.code("OWSETUP:abc"), .connected, .finding(device: "Mac"), .sent])
        #expect(received.sent == false)
        #expect(received.device == "Old phone")
        #expect(received.report?.added == [SetupItem(kind: .account, label: "pat@example.org")])
        let sent = try await client.sendSetup(code: "OWSETUP:xyz", step: { _ in }, ask: { _ in .cancel })
        #expect(sent.sent && sent.restored && sent.device == "New phone")
        #expect(await engine.commands == [
            CommandRequest(command: "setup.pair"), CommandRequest(command: "setup.send", params: ["code": "OWSETUP:xyz"])
        ])
    }

    @Test func aFailureSaysWhy() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "setup.import":
                [ScriptedEngine.error("setup.import_failed", "", payload: .object(["failure": .string("wrongPassphrase")]))]
            case "setup.pair": [ScriptedEngine.error("too_large", "")]
            default: [ScriptedEngine.error("setup.send_failed", "", payload: .object(["failure": .string("newer")]))]
            }
        }
        let client = try await started(engine)
        do {
            _ = try await client.importSetup(Data([1]), passphrase: "p", ask: { _ in .cancel })
            Issue.record("no failure")
        } catch {
            #expect(error.setupFailure == .wrongPassphrase)
        }
        do {
            _ = try await client.pairSetup(step: { _ in }, ask: { _ in .cancel })
            Issue.record("no failure")
        } catch {
            #expect(error.setupFailure == .tooLarge)
        }
        do {
            _ = try await client.sendSetup(step: { _ in }, ask: { _ in .cancel })
            Issue.record("no failure")
        } catch {
            // A failure of a newer engine is none this client tells apart.
            #expect(error.setupFailure == nil)
        }
    }

    /// The handover's import names itself one, and a question put all the same is cancelled, never
    /// answered for the owner.
    @Test func theHandoversImportIsOneAndAnswersNothing() async throws {
        let engine = ScriptedEngine()
        let answered = Answered()
        await engine.setSessionScript { _, _, session in
            let answer = await engine.ask(setupAsk("q1", ["kind": .string("list")]), session: session)
            answered.add(answer["text"]?.string ?? "")
            return [ScriptedEngine.result(.object(["added": .array([item("account", "pat@example.org")])]))]
        }
        let client = try await started(engine)
        let report = try await client.importSetupHandover(Data([1, 2]), passphrase: "six words")
        #expect(report.added == [SetupItem(kind: .account, label: "pat@example.org")])
        #expect(await engine.commands == [
            CommandRequest(
                command: "setup.import",
                params: ["data": Data([1, 2]).base64EncodedString(), "passphrase": "six words", "handover": "yes"])
        ])
        #expect(answered.all == ["cancel"])
    }
}

@Suite struct PushRegistryImportTests {
    /// The registry goes whole when it fits one piece, else in pieces, and what was kept comes back.
    @Test func theRegistryGoesWholeOrInPieces() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "transfer.upload":
                let received = (Int(request.params["offset"] ?? "0") ?? 0)
                    + (Data(base64Encoded: request.params["data"] ?? "")?.count ?? 0)
                return [ScriptedEngine.result(.object(["upload": .string("u1"), "received": .number(Double(received))]))]
            default:
                return [ScriptedEngine.result(.object([
                    "registrations": .number(2), "issued": .number(1), "skipped": .number(0)
                ]))]
            }
        }
        let client = try await started(engine)
        let kept = try await client.importPushRegistry(Data("{}".utf8))
        #expect(kept == PushRegistryImported(registrations: 2, issued: 1, skipped: 0))
        #expect(await engine.commands == [
            CommandRequest(command: "push.import_registry", params: ["data": Data("{}".utf8).base64EncodedString()])
        ])
        _ = try await client.importPushRegistry(Data(repeating: 1, count: 524_288 + 1))
        #expect(await engine.commands.dropFirst().map(\.command) == ["transfer.upload", "transfer.upload", "push.import_registry"])
        #expect(await engine.commands.last?.params == ["upload": "u1"])
    }
}

@Suite struct HandoverCarryTests {
    /// The handover finds a calendar again by its server's address: its id, or none when the engine
    /// has none there.
    @Test func aCalendarIsFoundByItsAddress() async throws {
        let engine = ScriptedEngine { request, _ in
            request.params["href"] == "/cal/work/"
                ? [ScriptedEngine.result(.object(["calendar": .string("k7")]))]
                : [ScriptedEngine.error("not_found")]
        }
        let client = try await started(engine)
        #expect(try await client.findCalendar(account: "a1", href: "/cal/work/") == "k7")
        #expect(try await client.findCalendar(account: nil, href: "subscription:X") == nil)
        #expect(await engine.commands == [
            CommandRequest(command: "calendar.find", params: ["account": "a1", "href": "/cal/work/"]),
            CommandRequest(command: "calendar.find", params: ["href": "subscription:X"])
        ])
    }

    /// A sender's mail is sorted by the sender's address.
    @Test func aSenderIsSortedByAddress() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["moved": .number(2)]))] }
        let client = try await started(engine)
        #expect(try await client.focus(senderAddress: "kim@example.org", to: .other) == 2)
        #expect(await engine.commands == [
            CommandRequest(command: "mail.focus", params: ["sender": "kim@example.org", "to": "other"])
        ])
    }
}
