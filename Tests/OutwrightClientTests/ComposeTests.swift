// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

private func started(_ engine: ScriptedEngine) async throws -> EngineClient {
    let client = EngineClient(connection: engine, name: "test", version: "1")
    _ = try await client.start()
    return client
}

@Suite struct ComposeTests {
    /// A start reads as the engine answers it; what it lacks is nothing, and a word it does not know
    /// is no protection.
    @Test func aStartReads() async throws {
        let engine = ScriptedEngine { request, _ in
            [ScriptedEngine.result(.object([
                "account": .string("a1"), "to": .array([.object(["name": .string("Bo"), "email": .string("bo@example.org")])]),
                "subject": .string("Sv: Hej"), "text": .string("\n\nA\n"), "html": .string(""), "signature": .string("A"),
                "quote": .object(["header": .array([.string("Från: Bo")]), "text": .string("Hej")]),
                "files": .array([.object(["index": .number(2), "name": .string("a.pdf"), "type": .string("application/pdf"), "size": .number(4)])]),
                "left_out": .number(-3), "reply": .bool(true), "protect": .string("both"), "original": .string("sideways")
            ]))]
        }
        let client = try await started(engine)
        let start = try await client.compose(.reply, id: "m1")
        #expect(await engine.commands == [CommandRequest(command: "mail.compose", params: ["kind": "reply", "id": "m1"])])
        #expect(start.to == [MailAddress(name: "Bo", email: "bo@example.org")])
        #expect(start.html == nil)
        #expect(start.quote?.header == ["Från: Bo"])
        #expect(start.files == [ComposeFile(index: 2, name: "a.pdf", type: "application/pdf", size: 4)])
        #expect(start.leftOut == 0)
        #expect(start.reply)
        #expect(start.protect == .both)
        #expect(start.original == nil)
        #expect(start.cc.isEmpty && !start.calendar && !start.unquoted)
    }

    /// A start reads the signature as HTML and whether the owner's part may show its web pictures;
    /// a daemon that says neither has no signature HTML and shows none.
    @Test func aStartReadsTheSignaturesHTMLAndPictures() async throws {
        let answers: [JSONValue] = [
            .object([
                "account": .string("a1"), "subject": .string(""), "text": .string("\n\nA"), "signature": .string("A"),
                "html": .string("<div><br></div><div id=\"Signature\"><div>A</div></div>"),
                "signature_html": .string("<div>A</div>"), "remote_pictures": .bool(true), "files": .array([])
            ]),
            .object(["account": .string("a1"), "subject": .string(""), "text": .string("\n\nA"), "signature": .string("A"), "files": .array([])])
        ]
        let calls = Mutex(0)
        let engine = ScriptedEngine { _, _ in
            let n = calls.withLock { count in
                count += 1
                return count
            }
            return [ScriptedEngine.result(answers[min(n, answers.count) - 1])]
        }
        let client = try await started(engine)
        let start = try await client.compose(.new)
        #expect(start.signatureHTML == "<div>A</div>")
        #expect(start.remotePictures)
        #expect(start.html == "<div><br></div><div id=\"Signature\"><div>A</div></div>")
        let older = try await client.compose(.new)
        #expect(older.signatureHTML.isEmpty)
        #expect(!older.remotePictures)
    }

    /// A formatted message goes as its HTML, and its text is left for the engine to make from it.
    @Test func aFormattedMessageGoesAsHTML() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["draft": .string("m9"), "sent": .bool(false)]))] }
        let client = try await started(engine)
        _ = try await client.write(WriteRequest(kind: .new, to: [MailAddress(email: "bo@example.org")], subject: "Hej",
            text: "Hej Bo", html: "<p>Hej <b>Bo</b></p>"))
        let params = try #require(await engine.commands.first { $0.command == "mail.write" }?.params)
        #expect(params["html"] == "<p>Hej <b>Bo</b></p>")
        #expect(params["text"] == nil)
        #expect(params["document"] == nil)
    }

    /// A write hands the message over whole: every list (a name quoted so the engine reads one
    /// address), its own part, and the owner's yes when given.
    @Test func aWriteIsTheMessageWhole() async throws {
        let chosen = Mutex<[Bool]>([])
        let engine = ScriptedEngine { _, yes in
            chosen.withLock { $0.append(yes) }
            return [ScriptedEngine.result(.object(["draft": .string("m9"), "sent": .bool(true)]))]
        }
        let client = try await started(engine)
        let answer = try await client.write(
            WriteRequest(
                kind: .draft, id: "m9", account: "a1",
                to: [MailAddress(name: "Ek, \"Bo\"", email: "bo@example.org"), MailAddress(email: "eva@example.org")],
                subject: "Hej", text: "Text", send: true, protect: .sign),
            chosen: true)
        #expect(answer == WriteAnswer(draft: "m9", sent: true))
        let params = try #require(await engine.commands.first { $0.command == "mail.write" }?.params)
        #expect(params == [
            "kind": "draft", "id": "m9", "account": "a1", "whole": "yes", "send": "yes",
            "to": "\"Ek, Bo\" <bo@example.org>, eva@example.org", "cc": "", "bcc": "", "subject": "Hej",
            "text": "Text", "protect": "sign"
        ])
        #expect(chosen.withLock { $0 } == [true])
    }

    /// Small files go inline; together over a mebibyte each goes by upload first, piece by piece.
    @Test func filesOverTheInlineLimitGoByUpload() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "transfer.upload":
                let received = Int(request.params["offset"] ?? "0") ?? 0
                    + (Data(base64Encoded: request.params["data"] ?? "")?.count ?? 0)
                return [ScriptedEngine.result(.object([
                    "upload": .string(request.params["upload"] ?? "u\(request.params["size"] ?? "")"),
                    "received": .number(Double(received))
                ]))]
            default:
                return [ScriptedEngine.result(.object(["draft": .string("m1"), "sent": .bool(false)]))]
            }
        }
        let client = try await started(engine)
        let small = OutgoingFile(name: "a.txt", type: "text/plain", data: Data("hej".utf8))
        _ = try await client.write(WriteRequest(kind: .new, files: [small]))
        let inline = try #require(await engine.commands.last?.params["attachments"])
        #expect(inline.contains(Data("hej".utf8).base64EncodedString()))
        #expect(await engine.commands.count == 1)

        let big = OutgoingFile(name: "b.bin", type: "application/octet-stream", data: Data(count: (1 << 20) + 10))
        _ = try await client.write(WriteRequest(kind: .new, files: [big]))
        let uploads = await engine.commands.filter { $0.command == "transfer.upload" }
        #expect(uploads.map { $0.params["offset"] } == ["0", "524288", "1048576"])
        #expect(uploads.first?.params["size"] == String((1 << 20) + 10))
        #expect(uploads.dropFirst().allSatisfy { $0.params["upload"] == "u\((1 << 20) + 10)" })
        let named = try #require(await engine.commands.last?.params["attachments"])
        #expect(named.contains("\"upload\":\"u\((1 << 20) + 10)\""))
        #expect(!named.contains("\"data\""))
    }

    @Test func pendingChangesRead() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "mail.pending":
                return [ScriptedEngine.result(.object(["pending": .array([
                    .object(["id": .string("p1"), "account": .string("a1"), "kind": .string("send"), "message": .string("m4"),
                        "attempts": .number(2), "code": .string("server_failed")]),
                    .object(["id": .string("p2"), "account": .string("a1"), "kind": .string("folderCreate"), "attempts": .number(0)])
                ])]))]
            default:
                return [ScriptedEngine.result(.object(["id": .string(request.params["id"] ?? "")]))]
            }
        }
        let client = try await started(engine)
        let pending = try await client.pending(account: "a1")
        #expect(pending.map(\.isSend) == [true, false])
        #expect(pending.first == PendingChange(id: "p1", account: "a1", kind: "send", message: "m4", attempts: 2, code: "server_failed"))
        #expect(await engine.commands.map(\.command) == ["mail.pending"])
        #expect(await engine.commands.first?.params == ["account": "a1"])
    }
}
