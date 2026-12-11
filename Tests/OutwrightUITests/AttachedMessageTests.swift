// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// #231: a message attached to another (a forwarded .eml) opens as a message, never as its source.
@MainActor @Suite struct AttachedMessageTests {
    static let source = Data("From: bo@example.org\r\nSubject: Hi\r\nContent-Type: text/plain\r\n\r\nHello\r\n".utf8)

    @Test func anAttachedMessageIsPresentedAsAMessage() {
        let declared = MailAttachmentData(name: "Årets julkalender.eml", type: "message/rfc822", data: Self.source)
        #expect(AttachmentFiles.presentation(declared) == .message)
        let global = MailAttachmentData(name: "x", type: "Message/Global; charset=utf-8", data: Self.source)
        #expect(AttachmentFiles.presentation(global) == .message)
        let generic = MailAttachmentData(name: "calendar.EML", type: "application/octet-stream", data: Self.source)
        #expect(AttachmentFiles.presentation(generic) == .message)
        // A .eml name under a type that says what the bytes are is that type's.
        let text = MailAttachmentData(name: "notes.eml", type: "text/plain", data: Data("Hello".utf8))
        #expect(AttachmentFiles.presentation(text) == .quickLook)
    }

    @Test func aListedPartIsKnownAsAMessageWithoutItsBytes() {
        #expect(AttachmentFiles.isMessage(name: "a.eml", type: "message/rfc822"))
        #expect(AttachmentFiles.isMessage(name: "a.eml", type: ""))
        #expect(!AttachmentFiles.isMessage(name: "a.pdf", type: "application/pdf"))
        #expect(!AttachmentFiles.isMessage(name: "a.eml", type: "application/pdf"))
        // A name too long to show whole is known by its own extension, as the engine knows it.
        let long = String(repeating: "x", count: 300) + ".eml"
        #expect(AttachmentFiles.isMessage(name: long, type: "application/octet-stream"))
    }

    /// The attached message is read from the engine (`mail.attached`) with the pictures its HTML
    /// shows, which are not listed as files; its own files, a message attached to it among them,
    /// are listed under its own id.
    @Test func anAttachedMessageOpensWithItsPicturesAndFiles() async throws {
        var id = ""
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            id = await mail.add(account, subject: "Fwd: calendar")
            await mail.setBody(id, FakeMailEngine.Body(parts: [
                FakeMailEngine.Part(name: "calendar.eml", type: "message/rfc822", data: Self.source)
            ]))
            await mail.setBody(id + ".0", FakeMailEngine.Body(
                text: "The calendar", html: #"<p>The calendar <img src="cid:logo@x"></p>"#, parts: [
                    FakeMailEngine.Part(name: "logo.png", type: "image/png", data: png, contentID: "<logo@x>"),
                    FakeMailEngine.Part(name: "first.eml", type: "message/rfc822", data: Self.source)
                ], subject: "Årets julkalender"))
        }
        let model = AttachedMessageModel(app: world.app, message: id, index: 0)
        await model.open()
        #expect(!model.failed)
        #expect(model.message?.subject == "Årets julkalender")
        #expect(model.message?.id == id + ".0")
        #expect(model.content?.pictures[CIDSchemeHandler.normalize("logo@x")]?.data == png)
        #expect(model.content?.files.map(\.name) == ["first.eml"])
    }

    @Test func anAttachedMessageTheEngineCannotGiveFails() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            id = await mail.add(account, subject: "Fwd: nothing")
        }
        let model = AttachedMessageModel(app: world.app, message: id, index: 3)
        await model.open()
        #expect(model.failed)
        #expect(model.message == nil)
    }

    /// One the engine cannot read as a message is offered as a file to share, its bytes fetched.
    @Test func anAttachedMessageTheEngineCannotReadIsOfferedAsAFile() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            id = await mail.add(account, subject: "Fwd: broken")
            await mail.setBody(id, FakeMailEngine.Body(parts: [
                FakeMailEngine.Part(name: "broken.eml", type: "message/rfc822", data: Data("no header".utf8))
            ]))
        }
        let model = AttachedMessageModel(app: world.app, message: id, index: 0)
        await model.open()
        #expect(model.failed)
        #expect(model.file?.name == "broken.eml")
        #expect(model.file?.data == Data("no header".utf8))
    }
}
