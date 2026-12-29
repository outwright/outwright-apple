// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// A message read on the engine: opened while the engine is still waking, what the owner folded
/// meanwhile, protection as the engine found it, a file fetched on its own, and a body that comes
/// late or fails after its row was shown.
@MainActor @Suite struct ReadingEngineScenarioTests {
    @Test(.scenario) func aMessageOpenedOnTheEngine() async throws {
        var waking = ""
        var folded = ""
        var sealed = ""
        var noKey = ""
        var report = ""
        var late = ""
        var failing = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            waking = await mail.add(account, subject: "Lunch")
            folded = await mail.add(account, subject: "Fold")
            for id in [waking, folded] { await mail.setBody(id, FakeMailEngine.Body(text: "See you at noon")) }
            sealed = await mail.add(account, subject: "...")
            await mail.setBody(sealed, FakeMailEngine.Body(
                text: "Quarterly numbers", html: #"<p>Numbers</p><img src="https://example.org/t.png">"#, subject: "Budget",
                protection: [
                    "decryption": .string("decrypted"), "signature": .string("verified"), "signer": .string("0A1B2C3D"),
                    "protection": .string("openpgp"), "allows_remote_content": .bool(false)
                ]))
            noKey = await mail.add(account, subject: "...")
            await mail.setBody(noKey, FakeMailEngine.Body(
                text: "", subject: "...", protection: ["decryption": .string("key_not_here"), "protection": .string("openpgp")]))
            report = await mail.add(account, subject: "Report")
            await mail.setBody(report, FakeMailEngine.Body(parts: [
                FakeMailEngine.Part(name: "small.pdf"), FakeMailEngine.Part(name: "other.pdf", data: Data(repeating: 7, count: 2_000))
            ]))
            late = await mail.add(account, subject: "Late")
            await mail.setBody(late, FakeMailEngine.Body(text: "Here at last"))
            failing = await mail.add(account, subject: "Failing")
        }
        defer { world.close() }

        try await step("a message opened while the engine is still waking is open, with its text and read, once it answers") {
            world.app.engineStatus = .starting
            let model = ThreadModel(app: world.app, message: waking)
            let opening = Task { @MainActor in await model.open() }
            #expect(!model.failed)
            world.app.engineStatus = .ready
            _ = try await finished(opening)
            await model.settled()
            #expect(model.items.map(\.isExpanded) == [true])
            #expect(model.items.last?.content?.text == "See you at noon")
            #expect(model.items.first?.row.unread == false)
        }
        try await step("a message the owner folded while the engine was away stays folded when it answers") {
            let model = ThreadModel(app: world.app, message: folded)
            await model.open()
            await model.settled()
            world.app.engineSuspended = true
            await model.open()
            await model.toggle(folded)
            world.app.engineSuspended = false
            world.app.engineAnsweredAgain()
            await model.settled()
            #expect(model.items.map(\.isExpanded) == [false])
        }
        try await step("an encrypted and signed message shows its protection as the engine found it, and no remote pictures are offered") {
            let model = ThreadModel(app: world.app, message: sealed)
            await model.open()
            #expect(model.subject == "Budget")
            let content = try #require(model.items.first?.content)
            let facts = try #require(content.facts)
            #expect(facts.decryption == .decrypted && facts.signature == .verified)
            #expect(facts.signer == "0A1B2C3D" && facts.protection == "openpgp" && !facts.allowsRemoteContent)
            #expect(content.hasRemotePictures && !content.offersRemotePictures)
            model.allowPictures(sealed)
            #expect(model.items.first?.allowsRemote == false)
        }
        try await step("a message encrypted to keys none of which this device holds is told from a damaged one") {
            let model = ThreadModel(app: world.app, message: noKey)
            await model.open()
            #expect(model.items.first?.content?.facts?.decryption == .keyNotHere)
        }
        try await step("a file is fetched from the engine by its place, and a place with none gives nothing") {
            let model = ThreadModel(app: world.app, message: report)
            await model.open()
            #expect(model.items.first?.content?.files.map(\.name) == ["small.pdf", "other.pdf"])
            let small = try #require(await world.app.attachment(report, index: 0))
            #expect(small.name == "small.pdf" && small.data == Data("%PDF".utf8))
            let other = try #require(await world.app.attachment(report, index: 1))
            #expect(other.data == Data(repeating: 7, count: 2_000))
            #expect(await world.app.attachment(report, index: 2) == nil)
        }
        try await step("a message not held shows its row at once while its body comes") {
            let (gate, open) = AsyncStream<Void>.makeStream()
            let (mail, engine) = (world.mail, world.engine)
            let told: JSONValue = .object(["messages": .array([.object(["id": .string(late), "subject": .string("Late")])])])
            await engine.setSessionScript { request, chosen, session in
                guard request.command == "mail.read" else { return await mail.answer(request, chosen: chosen) }
                await engine.emit(ScriptedEngine.progress("Held", payload: told), session: session)
                for await _ in gate { break }
                return await mail.answer(request, chosen: chosen)
            }
            let model = ThreadModel(app: world.app, message: late)
            let opening = Task { await model.open() }
            defer {
                open.finish()
                opening.cancel()
            }
            try await waitUntil("the held row shown") { model.items.last?.held?.subject == "Late" }
            #expect(model.items.last?.content == nil && model.items.last?.isLoading == true)
            #expect(model.items.last?.bodyFailed == false)
            open.yield()
            open.finish()
            _ = try await finished(opening)
            #expect(model.items.last?.content?.text == "Here at last")
        }
        try await step("a body that fails after its row was shown leaves the row, and only the body is marked failed") {
            let (mail, engine) = (world.mail, world.engine)
            let told: JSONValue = .object(["messages": .array([.object(["id": .string(failing), "subject": .string("Failing")])])])
            await engine.setSessionScript { request, chosen, session in
                guard request.command == "mail.read" else { return await mail.answer(request, chosen: chosen) }
                await engine.emit(ScriptedEngine.progress("Held", payload: told), session: session)
                return [ScriptedEngine.error("server_failed")]
            }
            let model = ThreadModel(app: world.app, message: failing)
            await model.open()
            #expect(model.items.last?.row.subject == "Failing" && model.items.last?.held?.subject == "Failing")
            #expect(model.items.last?.bodyFailed == true && model.items.last?.content == nil)
            #expect(!model.failed)
        }
    }
}
