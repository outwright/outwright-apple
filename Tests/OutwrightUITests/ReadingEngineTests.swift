// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// Reading on the engine: a conversation opens from `mail.read`, attachments come through
/// `mail.attachment` and its download, protection shows as it does today, and the meeting card
/// answers through `calendar.respond`.
@MainActor @Suite struct ReadingEngineTests {
    @Test func testMessageOpensAndMarksRead() async throws {
        var ids: [String] = []
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            ids.append(await mail.add(account, subject: "Lunch", thread: "t1"))
            ids.append(await mail.add(account, subject: "Re: Lunch", thread: "t1"))
            await mail.setBody(ids[1], FakeMailEngine.Body(text: "See you at noon"))
        }
        let model = ThreadModel(app: world.app, message: ids[1])
        await model.open()
        await model.settled()

        #expect(model.items.map(\.id) == ids)
        #expect(model.items.map(\.isExpanded) == [false, true])
        #expect(model.items.last?.content?.text == "See you at noon")
        #expect(model.subject == "Re: Lunch")
        let marks = await world.commands("mail.mark")
        #expect(marks.count == 1)
        #expect(marks.first?.params["read"] == "yes")
        #expect(Set(marks.first?.params["ids"]?.split(separator: ",").map(String.init) ?? []) == Set(ids))
        for id in ids {
            #expect(await world.mail.message(id)?.unread == false)
        }
    }

    /// A tapped notification opens the message while the engine is still waking: once it answers,
    /// the message is open with its text, as if it had been asked for then (#169).
    @Test func testMessageOpenedBeforeTheEngineAnswersIsOpenWhenItDoes() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            id = await mail.add(account, subject: "Lunch")
            await mail.setBody(id, FakeMailEngine.Body(text: "See you at noon"))
        }
        world.app.engineSuspended = true
        let model = ThreadModel(app: world.app, message: id)
        await model.open()
        await model.settled()
        #expect(!model.failed)

        world.app.engineSuspended = false
        world.app.engineAnsweredAgain()
        await model.settled()

        #expect(model.items.map(\.isExpanded) == [true])
        #expect(model.items.last?.content?.text == "See you at noon")
        #expect(model.items.first?.row.unread == false)
    }

    /// What the owner folded while the engine was away stays folded when it answers (#169).
    @Test func testAMessageTheOwnerFoldedStaysFoldedWhenTheEngineAnswers() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            id = await mail.add(account, subject: "Lunch")
            await mail.setBody(id, FakeMailEngine.Body(text: "See you at noon"))
        }
        let model = ThreadModel(app: world.app, message: id)
        await model.open()
        await model.settled()
        world.app.engineSuspended = true
        await model.open()
        await model.toggle(id)
        world.app.engineSuspended = false
        world.app.engineAnsweredAgain()
        await model.settled()

        #expect(model.items.map(\.isExpanded) == [false])
    }

    @Test func testAttachmentDownloads() async throws {
        let large = Data((0..<(1_300 << 10)).map { UInt8($0 % 251) })
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            id = await mail.add(account, subject: "Report")
            await mail.setBody(id, FakeMailEngine.Body(parts: [
                FakeMailEngine.Part(name: "small.pdf"),
                FakeMailEngine.Part(name: "large.pdf", data: large)
            ]))
        }
        let model = ThreadModel(app: world.app, message: id)
        await model.open()
        #expect(model.items.first?.content?.files.map(\.name) == ["small.pdf", "large.pdf"])

        let small = try #require(await world.app.attachment(id, index: 0))
        #expect(small.name == "small.pdf")
        #expect(small.data == Data("%PDF".utf8))
        let read = try #require(await world.app.attachment(id, index: 1))
        #expect(read.data == large)
        #expect(await world.commands("transfer.download").count == 3)
        #expect(await world.app.attachment(id, index: 2) == nil)
    }

    @Test func testEncryptedMessageShowsAsToday() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            id = await mail.add(account, subject: "...")
            await mail.setBody(id, FakeMailEngine.Body(
                text: "Quarterly numbers", html: #"<p>Numbers</p><img src="https://example.org/t.png">"#,
                subject: "Budget",
                protection: [
                    "decryption": .string("decrypted"), "signature": .string("verified"),
                    "signer": .string("0A1B2C3D"), "protection": .string("openpgp"),
                    "allows_remote_content": .bool(false)
                ]))
        }
        let model = ThreadModel(app: world.app, message: id)
        await model.open()

        #expect(model.subject == "Budget")
        let item = try #require(model.items.first)
        let content = try #require(item.content)
        let facts = try #require(content.facts)
        #expect(facts.decryption == .decrypted)
        #expect(content.hasRemotePictures)
        #expect(!content.offersRemotePictures)
        model.allowPictures(id)
        #expect(model.items.first?.allowsRemote == false)
        // What the protection's reading marks are handed, as the engine found it.
        #expect(facts.signature == .verified)
        #expect(facts.signer == "0A1B2C3D")
        #expect(facts.protection == "openpgp")
        #expect(!facts.allowsRemoteContent)
    }

    /// A message encrypted only to keys none of which this device holds is told from a damaged one.
    @Test func testKeyNotHereDecodes() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            id = await mail.add(account, subject: "...")
            await mail.setBody(id, FakeMailEngine.Body(
                text: "", subject: "...",
                protection: ["decryption": .string("key_not_here"), "protection": .string("openpgp")]))
        }
        let model = ThreadModel(app: world.app, message: id)
        await model.open()
        #expect(model.items.first?.content?.facts?.decryption == .keyNotHere)
    }

    @Test func testInvitationCardResponds() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            id = await mail.add(account, subject: "Invitation: Planning", from: "org@example.org")
            await mail.setInvitation(id, .object([
                "method": .string("request"), "shown": .bool(true), "can_answer": .bool(true),
                "can_withhold_reply": .bool(true),
                "event": .object([
                    "id": .string("e5"), "calendar": .string("k1"), "account": .string(account),
                    "start": .string("2026-11-20T09:00:00Z"), "end": .string("2026-11-20T10:00:00Z"),
                    "title": .string("Planning"), "status": .string("confirmed"), "show_as": .string("busy"),
                    "invitation": .bool(true), "response": .string("needsAction"),
                    "organizer": .object(["name": .string("Org"), "email": .string("org@example.org")])
                ])
            ]))
        }
        let card = InvitationCardModel(app: world.app, message: id)
        await card.reload()
        #expect(card.isShown)
        #expect(card.canAnswer)
        #expect(card.headline == .invited)
        #expect(card.title == "Planning")
        #expect(card.organizer == "Org")

        try await card.answer(.accept, sendReply: false, forOccurrence: false, comment: "Late")
        let responds = await world.commands("calendar.respond")
        #expect(responds.count == 1)
        #expect(responds.first?.params["id"] == "e5")
        #expect(responds.first?.params["answer"] == "accept")
        #expect(responds.first?.params["send"] == "no")
        #expect(responds.first?.params["comment"] == nil)
        #expect(card.response == "accepted")
    }
}
