// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import ImageIO
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import OutwrightUI

/// A message written, as the owner's session goes: started by the engine, From and its signature,
/// the recipients, files and pictures, what counts as a change, leaving the sheet while the engine
/// is slow or fails, and the formatting bar. One fake engine; each message is a model on it.
@MainActor @Suite struct ComposeScenarioTests {
    private static let anna = ComposeAccount(
        id: "a1", name: "Anna", email: "anna@example.org",
        senders: [EngineSender(address: "info@example.org", name: "Info"), EngineSender(address: "sales@example.org")])
    private static let bo = ComposeAccount(id: "a2", name: "Bo", email: "bo@other.example")
    /// An account whose messages start with no signature.
    private static let cy = ComposeAccount(
        id: "a3", name: "Cy", email: "cy@example.org", senders: [EngineSender(address: "info@example.org")])
    private let boAddress = MailAddress(email: "bo@example.org")

    private nonisolated static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==") ?? Data()

    /// A picture of the kind given, `width` by `height` pixels.
    private nonisolated static func picture(_ type: UTType, width: Int = 2, height: Int = 2) -> Data? {
        let pixels = [UInt8](repeating: 200, count: width * height * 4)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    private func sentContentIDs(_ rig: ComposeRig) async throws -> [String?] {
        let write = try #require(await rig.writes().last)
        let files = try #require(write["attachments"]?.data(using: .utf8))
        let list = try #require(try JSONSerialization.jsonObject(with: files) as? [[String: String]])
        return list.map { $0["content_id"] }
    }

    @Test(.scenario) func aMessageFromStartToSend() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.setSignature("Anna A", for: "a1")
            await writing.setSignature("Info I", for: "a1|info@example.org")
            await writing.setSignature("Sales S", for: "a1|sales@example.org")
            await writing.setSignature("Bo B", for: "a2")
            await writing.setSignature("Info C", for: "a3|info@example.org")
            await writing.setPeople([MailAddress(name: "Bo", email: "bo@example.org")])
        }
        let accounts = [Self.anna, Self.bo]

        try await step("a new message starts from the account in view, else the default, else the first") {
            let inView = try await rig.model(.new, accounts: accounts, accountInView: "a2")
            #expect(inView.from == "a2")
            #expect(await rig.commands("mail.compose").last?.params["account"] == "a2")
            let defaulted = try await rig.model(.new, accounts: accounts, defaultAccount: "a2")
            #expect(defaulted.from == "a2")
            let view = try await rig.model(.new, accounts: accounts, accountInView: "a1", defaultAccount: "a2")
            #expect(view.from == "a1", "the account in view wins over the default")
            let gone = try await rig.model(.new, accounts: accounts, defaultAccount: "a9")
            #expect(gone.from == "a1", "an account that is gone is not used")
            #expect(gone.senders.map(\.address) == ["", "info@example.org", "sales@example.org", ""])
            #expect(gone.senders.map(\.account) == ["a1", "a1", "a1", "a2"])
            let alone = try await rig.model(.new, accounts: [ComposeRig.anna], accountInView: "a1")
            #expect(alone.senders.count == 1)
        }
        try await step("a mailto link from another app is a new message the engine starts from the link") {
            await rig.writing.start("mailto", [
                "account": .string("a1"), "to": addressesJSON("anna@example.org"), "cc": addressesJSON("bo@example.org"),
                "subject": .string("Hi"), "text": .string("Line 1\n\n")
            ])
            let link = "mailto:anna@example.org?cc=bo@example.org&subject=Hi&body=Line%201"
            let model = try await rig.model(.mailto(link), accounts: accounts, accountInView: "a1")
            let asked = try #require(await rig.commands("mail.compose").last)
            #expect(asked.params["mailto"] == link && (asked.params["kind"] ?? "new") == "new" && asked.params["id"] == nil)
            #expect(model.to.map(\.email) == ["anna@example.org"] && model.cc.map(\.email) == ["bo@example.org"])
            #expect(model.subject == "Hi" && model.purpose == .new)
        }
        try await step("a reply is what the engine starts: its recipients, subject and quote, from the address it chose") {
            await rig.writing.start("reply", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "subject": .string("Sv: Möte"),
                "from": .object(["email": .string("INFO@example.org")]), "text": .string("\n\n"), "reply": .bool(true),
                "quote": .object([
                    "header": .array([.string("Från: Bo <bo@example.org>"), .string("Ämne: Möte")]),
                    "text": .string("Ses i morgon klockan tio.")
                ])
            ])
            let reply = try await rig.model(.reply("m1"), accounts: accounts, accountInView: "a2")
            #expect(reply.from == "a1", "the engine's account, not the one in view")
            let asked = try #require(await rig.commands("mail.compose").last)
            #expect(asked.params["kind"] == "reply" && asked.params["id"] == "m1")
            #expect(reply.subject == "Sv: Möte" && reply.purpose == .reply)
            #expect(reply.to.map(\.email) == ["bo@example.org"])
            #expect(reply.quoted?.text == "Ses i morgon klockan tio.")
            #expect(reply.quoted?.header.first == "Från: Bo <bo@example.org>")
            #expect(reply.sender == ComposeSender(account: "a1", address: "info@example.org"))
            reply.typed("<div>Gärna.</div>")
            try await reply.send()
            let write = try #require(await rig.writes().last)
            #expect(write["kind"] == "reply" && write["id"] == "m1" && write["whole"] == "yes")
            #expect(write["html"] == "<div>Gärna.</div>")
            #expect(write["html"]?.contains("Ses i morgon") == false, "the engine quotes, not the phone")
        }
        try await step("a draft kept from an address the account no longer has says so until the owner picks one") {
            await rig.writing.start("draft", [
                "account": .string("a1"), "from": .object(["email": .string("anna@example.org")]),
                "from_gone": .string("old@example.org"), "text": .string("Hej")
            ])
            let model = try await rig.model(.draft("d1"), accounts: [Self.anna])
            #expect(model.fromGone == "old@example.org")
            #expect(model.sender == ComposeSender(account: "a1"))
            model.choose(ComposeSender(account: "a1", address: "info@example.org"))
            await model.signatureSwap?.value
            #expect(model.fromGone == nil)
            await rig.writing.start("draft", [
                "account": .string("a1"), "from": .object(["email": .string("info@example.org")]), "text": .string("Hej")
            ])
            #expect(try await rig.model(.draft("d1"), accounts: [Self.anna]).fromGone == nil)
        }
        try await step("choosing another address swaps the signature, and the write carries the address") {
            let model = try await rig.model(.new, accounts: [Self.anna], accountInView: "a1")
            let editor = FakeComposeEditor()
            model.editor = editor
            model.choose(ComposeSender(account: "a1", address: "info@example.org"))
            await model.signatureSwap?.value
            #expect(editor.signatures == ["Info I"])
            model.subject = "Hej"
            try await model.close()
            #expect(await rig.writes().last?["from"] == "info@example.org")
            let own = try await rig.model(.new, accounts: [Self.anna], accountInView: "a1")
            own.subject = "Hej"
            try await own.close()
            #expect(await rig.writes().last?["from"] == "anna@example.org")
        }
        try await step("a signature is added where the message started without one, and not put back once the owner removed it") {
            let model = try await rig.model(.new, accounts: [Self.cy], accountInView: "a3")
            let editor = FakeComposeEditor()
            model.editor = editor
            model.choose(ComposeSender(account: "a3", address: "info@example.org"))
            await model.signatureSwap?.value
            #expect(editor.added == [true])
            await rig.writing.setSignature("Sales C", for: "a3|sales@example.org")
            model.choose(ComposeSender(account: "a3", address: "sales@example.org"))
            await model.signatureSwap?.value
            #expect(editor.added == [true, false], "once added it is the owner's to remove")
            await rig.writing.start("forward", [
                "account": .string("a1"), "text": .string("\n\nAnna A\n"), "signature": .string("Anna A"),
                "html": .string("<div><br></div><div id=\"Signature\">Anna A</div>")
            ])
            let started = try await rig.model(.forward("m1"), accounts: [Self.anna], accountInView: "a1")
            let second = FakeComposeEditor()
            started.editor = second
            started.choose(ComposeSender(account: "a1", address: "info@example.org"))
            await started.signatureSwap?.value
            #expect(second.added == [false], "one the message started with, removed by the owner, is not put back")
        }
        try await step("a signature the engine cannot give is said, the old one stays, and choosing again tries again") {
            let model = try await rig.model(.new, accounts: accounts, accountInView: "a1")
            let editor = FakeComposeEditor()
            model.editor = editor
            await rig.writing.setStartFailure("server_failed")
            model.choose(ComposeSender(account: "a2"))
            await model.signatureSwap?.value
            #expect(model.signatureNotChanged && editor.signatures.isEmpty)
            await rig.writing.setStartFailure(nil)
            model.choose(ComposeSender(account: "a2"))
            await model.signatureSwap?.value
            #expect(!model.signatureNotChanged && editor.signatures == ["Bo B"])
        }
        try await step("the sheet does not wait for the people to suggest, who are the sending account's, read again for another") {
            await rig.writing.hold("mail.people")
            let before = await rig.commands("mail.people").count
            let came = Came()
            let started = Task {
                let model = await rig.start(.new, accounts: accounts, accountInView: "a1")
                came.yes = true
                return model
            }
            try await rig.writing.whenHeld("mail.people")
            try await waitUntil("the model came while the people were held") { came.yes }
            await rig.writing.release("mail.people")
            let model = try #require(try await finished(started).get())
            try await waitUntil("the people suggested") { !model.suggestions(for: "bo").isEmpty }
            #expect(model.suggestions(for: "bo").map(\.email) == ["bo@example.org"])
            await model.peopleRead?.value
            model.choose(ComposeSender(account: "a2"))
            await model.signatureSwap?.value
            await model.peopleRead?.value
            let asked = await rig.commands("mail.people").dropFirst(before).map { $0.params["account"] }
            #expect(asked == ["a1", "a2"])
        }
        try await step("typed addresses are enough to send, suggestions are for the line in focus, each line goes as typed") {
            var typed = TypedRecipients()
            #expect(!typed.canSend(hasRecipients: false) && typed.canSend(hasRecipients: true))
            typed[.to] = "not an address"
            #expect(!typed.canSend(hasRecipients: false))
            typed[.bcc] = "Bo Ek <bo@example.org>, cy@example.org"
            #expect(typed.canSend(hasRecipients: false))
            #expect(typed.addresses.map(\.email) == ["bo@example.org", "cy@example.org"])
            var asking = TypedRecipients()
            asking[.cc] = "  bo "
            #expect(asking.query(in: .cc) == "bo" && asking.query(in: .to) == nil)
            #expect(asking.query(in: .subject) == nil && asking.query(in: nil) == nil)
            asking[.cc] = "   "
            #expect(asking.query(in: .cc) == nil)
            var lines = TypedRecipients()
            lines[.to] = "bo@example.org"
            lines[.cc] = ""
            lines[.subject] = "Hej"
            #expect(lines.recipientLines == [.to: "bo@example.org", .cc: ""])
        }
        try await step("recipients copy and paste as text: a name with a comma stays one, a line break never splits the list") {
            let maja = MailAddress(name: "Maja Ek", email: "maja.ek@example.org")
            let text = RecipientClipboard.text([maja, boAddress])
            #expect(RecipientClipboard.recipients(from: text, as: MailAddress.self) == [maja, boAddress])
            #expect(RecipientClipboard.recipients(
                from: "Maja Ek <maja.ek@example.org>\nbo@example.org", as: MailAddress.self) == [maja, boAddress])
            #expect(RecipientClipboard.recipients(from: "hello", as: MailAddress.self).isEmpty)
            let ek = MailAddress(name: "Ek, Maja", email: "maja.ek@example.org")
            let back = RecipientClipboard.recipients(from: RecipientClipboard.text([ek, boAddress]), as: MailAddress.self)
            #expect(back.map(\.email) == ["maja.ek@example.org", "bo@example.org"])
            let odd = RecipientClipboard.text([MailAddress(name: "Maja\r\nEk", email: "maja.ek@example.org")])
            #expect(!odd.contains("\r") && !odd.contains("\n"))
        }
        try await step("a draft's picture the text names is no chip, a file it never named is kept whatever is edited") {
            await rig.writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "text": .string("Titta"),
                "html": .string("<div>Titta</div><img src=\"cid:pic1&#64;example.org\">"),
                "files": .array([
                    .object([
                        "index": .number(1), "name": .string("pic.png"), "type": .string("image/png"), "size": .number(3),
                        "content_id": .string("pic1@example.org")
                    ]),
                    .object([
                        "index": .number(2), "name": .string("other.bin"), "type": .string("application/octet-stream"),
                        "size": .number(3), "content_id": .string("other@example.org")
                    ])
                ])
            ])
            await rig.writing.setFile(1, name: "pic.png", type: "image/png", data: Data([1, 2, 3]))
            await rig.writing.setFile(2, name: "other.bin", data: Data([4, 5, 6]))
            let model = try await rig.model(.draft("m6"))
            #expect(model.chips.map { model.attachments[$0].name } == ["other.bin"])
            let editor = FakeComposeEditor()
            model.editor = editor
            #expect(model.attachShot(Data([0xFF, 0xD8, 1]), at: Date()) == nil)
            #expect(model.attach(MailAttachmentData(name: "a.pdf", type: "application/pdf", data: Data([1]))))
            #expect(model.chips.map { model.attachments[$0].name } == ["other.bin", "a.pdf"])
            #expect(editor.pictures.count == 1, "a photo goes into the text, not into a chip")
            model.typed("<div>Hej</div><div>Titta</div><img src=\"cid:pic1&#64;example.org\">")
            try await model.keep()
            #expect(try await sentContentIDs(rig).prefix(2) == ["pic1@example.org", "other@example.org"])
            model.typed("<div>Hej</div>")
            try await model.send()
            let sent = try await sentContentIDs(rig)
            #expect(sent.contains { $0 == "other@example.org" } && !sent.contains { $0 == "pic1@example.org" })
        }
        try await step("a picture taken out of the text leaves its room for files") {
            let model = try await rig.model(limit: 1_000)
            let picture = MailAttachmentData(name: "a.png", type: "image/png", data: Data(repeating: 1, count: 800))
            let id = try #require(model.attachInline(picture))
            model.typed(#"<div>Hej <img src="cid:\#(id)"></div>"#)
            let file = MailAttachmentData(name: "b.pdf", type: "application/pdf", data: Data(count: 500))
            #expect(!model.attach(file))
            model.typed("<div>Hej</div>")
            #expect(model.attach(file))
        }
        try await step("pictures pasted are taken one by one: one that is no picture is said, a kind not every reader shows goes as JPEG") {
            let model = try await rig.model()
            let tiff = try #require(Self.picture(.tiff))
            let ids = await model.editorPasted(
                [.init(type: "image/png", data: Data([1, 2, 3])), .init(type: "image/png", data: Self.png),
                 .init(type: "image/tiff", data: tiff)],
                failed: ComposeModel.AttachFailures())
            #expect(ids[0] == nil && ids[1] != nil && ids[2] != nil)
            #expect(model.attachments.map(\.type) == ["image/png", "image/jpeg"])
            #expect(model.attachments.compactMap(\.contentID) == ids.compactMap { $0 })
            #expect(model.takeEditorFailures().unreadable == 1)
            let tight = try await rig.model(limit: Self.png.count + 10)
            let two = await tight.editorPasted(
                [.init(type: "image/png", data: Self.png), .init(type: "image/png", data: Self.png)],
                failed: ComposeModel.AttachFailures(pastTheLimit: 2))
            #expect(two.map { $0 != nil } == [true, false])
            let failed = tight.takeEditorFailures()
            #expect(failed.tooLarge == 1 && failed.pastTheLimit == 2 && tight.takeEditorFailures().isEmpty)
        }
        try await step("files dropped in the text are attached, and a picture from the web pasted is fetched by the app, with no cookies") {
            let model = try await rig.model()
            await model.editorDropped(
                [.init(name: "a.pdf", type: "application/pdf", data: Data([1, 2]))],
                failed: ComposeModel.AttachFailures(tooLarge: 1))
            #expect(model.attachments.map(\.name) == ["a.pdf"] && model.attachments.first?.contentID == nil)
            #expect(model.takeEditorFailures().tooLarge == 1)
            let cookies = Mutex<[String]>([])
            let server = FakeHTTPServer { request in
                if let cookie = request.headers["cookie"] { cookies.withLock { $0.append(cookie) } }
                return request.path == "/a.png"
                    ? FakeHTTPResponse(status: 200, body: Self.png, headers: ["Content-Type": "image/png", "Set-Cookie": "x=1"])
                    : FakeHTTPResponse(status: 404)
            }
            let port = try await server.start()
            defer { server.stop() }
            let urls = try ["http://127.0.0.1:\(port)/a.png", "http://127.0.0.1:\(port)/b.png", "ftp://127.0.0.1/c.png",
                            "http://127.0.0.1:\(port)/a.png"].map { try #require(URL(string: $0)) }
            let ids = await model.editorFetched(urls)
            #expect(ids.map { $0 != nil } == [true, false, false, true])
            #expect(model.attachments.last?.data == Self.png && model.takeEditorFailures().unreadable == 2)
            #expect(cookies.withLock { $0 }.isEmpty)
        }
        try await step("a picked photo arrives as a file of its own, photos get distinct names, HEIC goes as JPEG") {
            let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 0x00, count: 64))
            let origin = FileManager.default.temporaryDirectory.appendingPathComponent("pick-\(UUID().uuidString).png")
            try bytes.write(to: origin)
            defer { try? FileManager.default.removeItem(at: origin) }
            let provider = NSItemProvider()
            provider.registerFileRepresentation(for: .png, visibility: .all) { done in
                done(origin, false, nil)
                return nil
            }
            let picked: PickedPhoto = try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadTransferable(type: PickedPhoto.self) { continuation.resume(with: $0) }
            }
            defer { try? FileManager.default.removeItem(at: picked.url) }
            #expect(picked.url != origin)
            #expect(try Data(contentsOf: picked.url) == bytes, "the copy outlives the picker's own file")
            func photo(_ type: UTType) throws -> URL {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("pic-\(UUID().uuidString)")
                    .appendingPathExtension(type.preferredFilenameExtension ?? "bin")
                try #require(Self.picture(type)).write(to: url)
                return url
            }
            let model = try await rig.model()
            let (first, second, heic) = (try photo(.jpeg), try photo(.jpeg), try photo(.heic))
            defer { for url in [first, second, heic] { try? FileManager.default.removeItem(at: url) } }
            let taken = Date(timeIntervalSince1970: 1_800_000_000)
            #expect(await model.attachPhoto(first, type: .jpeg, at: taken) == nil)
            #expect(await model.attachPhoto(second, type: .jpeg, at: taken) == nil)
            #expect(await model.attachPhoto(heic, type: .heic, at: Date()) == nil)
            let names = model.attachments.map(\.name)
            #expect(Set(names).count == 3 && names.allSatisfy { $0.hasSuffix(".jpg") })
            let converted = try #require(model.attachments.last)
            #expect(converted.type == "image/jpeg" && converted.data.prefix(3) == Data([0xFF, 0xD8, 0xFF]))
        }
        try await step("a converted photo is scaled to at most the set pixels on its longer side") {
            let wide = try #require(Self.picture(.png, width: 128, height: 64))
            let jpeg = try #require(ComposeModel.jpeg(from: wide, maxPixels: 32))
            let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
            let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(properties[kCGImagePropertyPixelWidth] as? Int == 32)
            #expect(properties[kCGImagePropertyPixelHeight] as? Int == 16)
        }
        try await step("the first keystroke counts at once, a body as kept is no change, a report redraws nothing") {
            let model = try await rig.model()
            #expect(!model.hasChanges)
            model.editorEdited()
            #expect(model.hasChanges)
            let kept = try await rig.model()
            kept.typed("<div>Hej</div>")
            try await kept.keep()
            #expect(!kept.hasChanges)
            kept.typed("<div>Hej</div>")
            #expect(!kept.hasChanges)
            kept.typed("<div>Hej Bo</div>")
            #expect(kept.hasChanges)
            let redrawn = Mutex(false)
            withObservationTracking {
                _ = kept.hasChanges
                _ = kept.chips
                _ = kept.hasContent
                _ = kept.attachments
                _ = kept.bodyHTML
            } onChange: {
                redrawn.withLock { $0 = true }
            }
            kept.typed("<div>He</div>")
            kept.editorEdited()
            #expect(!redrawn.withLock { $0 })
        }
        try await step("a sheet left while its send waits says the message was not sent when it fails, and kept it as a draft") {
            let app = AppModel()
            let model = try await rig.model()
            model.to = [boAddress]
            model.subject = "Skickas"
            await rig.writing.hold("mail.write")
            await rig.writing.failWrites(["server_failed"])
            let before = await rig.writes().count
            let sending = Task { try? await model.send() }
            try await rig.writing.whenHeld("mail.write")
            #expect(model.leavesAtOnce, "✕ leaves the sheet while the send waits")
            let gone = app.composeGone(model)
            await rig.writing.release("mail.write")
            _ = try await finished(sending)
            _ = try await finished(gone)
            #expect(app.messageNotSent && app.draftNotKept == nil)
            #expect(await rig.writes().dropFirst(before).map { $0["send"] } == ["yes", "no"])
        }
        try await step("a send the engine does not answer is neither said not sent nor written again, nor is a kept message's") {
            let app = AppModel()
            let model = try await rig.model()
            model.to = [boAddress]
            model.subject = "Skickas"
            await rig.writing.hold("mail.write")
            await rig.writing.failWrites(["not_answered"])
            let before = await rig.writes().count
            let sending = Task { try? await model.send() }
            try await rig.writing.whenHeld("mail.write")
            let gone = app.composeGone(model)
            await rig.writing.release("mail.write")
            _ = try await finished(sending)
            _ = try await finished(gone)
            #expect(!app.messageNotSent && app.draftNotKept == .notConfirmed)
            #expect(await rig.writes().dropFirst(before).map { $0["send"] } == ["yes"])
            let kept = try await rig.model()
            kept.to = [boAddress]
            kept.subject = "Skickas"
            try await kept.keep()
            kept.subject = "Skickas nu"
            await rig.writing.failWrites(["not_answered"])
            await #expect(throws: ComposeError.notConfirmed) { try await kept.send() }
            let again = AppModel()
            _ = try await finished(again.composeGone(kept))
            #expect(!again.messageNotSent && again.draftNotKept == .notConfirmed)
            #expect(await rig.writes().suffix(2).map { $0["send"] } == ["no", "yes"])
        }
        try await step("a send that waits and then goes says nothing more") {
            let app = AppModel()
            let model = try await rig.model()
            model.to = [boAddress]
            await rig.writing.hold("mail.write")
            let before = await rig.writes().count
            let sending = Task { try? await model.send() }
            try await rig.writing.whenHeld("mail.write")
            let gone = app.composeGone(model)
            await rig.writing.release("mail.write")
            _ = try await finished(sending)
            _ = try await finished(gone)
            #expect(!app.messageNotSent && app.draftNotKept == nil)
            #expect(await rig.writes().count == before + 1)
        }
        try await step("a new message's keep the engine did not answer may have made a draft: the next makes no second") {
            let model = try await rig.model()
            model.subject = "Utkast"
            await rig.writing.failWrites(["not_answered"])
            let before = await rig.writes().count
            await #expect(throws: ComposeError.notConfirmed) { try await model.keep() }
            model.subject = "Utkast 2"
            await #expect(throws: ComposeError.notConfirmed) { try await model.keep() }
            #expect(await rig.writes().count == before + 1)
        }
        try await step("a keep cut off after it went is not confirmed, one cut off before it went is a plain failure") {
            let model = try await rig.model()
            let plain = try await rig.model()
            model.subject = "Utkast"
            await rig.writing.hold("mail.write")
            let before = await rig.writes().count
            let keeping = Task { () -> ComposeError? in
                do throws(ComposeError) {
                    try await model.keep()
                    return nil
                } catch {
                    return error
                }
            }
            try await rig.writing.whenHeld("mail.write")
            await rig.engine.close()
            #expect(try await finished(keeping).get() == .notConfirmed)
            await rig.writing.release("mail.write")
            model.subject = "Utkast 2"
            await #expect(throws: ComposeError.notConfirmed) { try await model.keep() }
            #expect(await rig.writes().count == before + 1)
            plain.subject = "Utkast"
            await #expect(throws: ComposeError.store) { try await plain.keep() }
            #expect(await rig.writes().count == before + 1, "nothing was asked of a closed engine")
        }
    }

    /// Its own fake engine (the one above closed its connection): the sheet left while the draft is
    /// kept, and the bar and menu that format what is written.
    @Test(.scenario) func leavingTheSheetAndFormattingWhatIsWritten() async throws {
        let rig = try await ComposeRig.make()
        try await step("save draft from ✕ while the engine is slow shows it is kept, can be left, and keeps it once") {
            let app = AppModel()
            let model = try await rig.model()
            model.subject = "Utkast"
            await rig.writing.hold("mail.write")
            let closing = Task { await model.closeAsked() }
            try await rig.writing.whenHeld("mail.write")
            #expect(model.isClosing && model.leavesAtOnce)
            let gone = app.composeGone(model)
            await rig.writing.release("mail.write")
            #expect(try await finished(closing).get())
            _ = try await finished(gone)
            #expect(!model.isClosing && app.draftNotKept == nil)
            #expect(await rig.writes().count == 1)
        }
        try await step("a draft left while being kept that fails says so in the list") {
            let app = AppModel()
            let model = try await rig.model()
            model.subject = "Utkast"
            await rig.writing.hold("mail.write")
            await rig.writing.failWrites(["no_folder"])
            let closing = Task { await model.closeAsked() }
            try await rig.writing.whenHeld("mail.write")
            let gone = app.composeGone(model)
            await rig.writing.release("mail.write")
            #expect(try await finished(closing).get() == false)
            _ = try await finished(gone)
            #expect(app.draftNotKept == .noDraftsFolder)
        }
        try await step("the formatting bar shows the selection and its buttons apply to the editor") {
            let model = try await rig.model()
            model.editorSelected(EditorSelection(bold: true, list: .bullet, strikethrough: true))
            #expect(model.selection.bold)
            #expect(ComposeToolbar.isOn(.strikethrough, in: model.selection) && ComposeToolbar.isOn(.bold, in: model.selection))
            #expect(!ComposeToolbar.isOn(.italic, in: model.selection) && !ComposeToolbar.isOn(.numberedList, in: model.selection))
            #expect(ComposeToolbar.isOn(.bulletList, in: model.selection) && !ComposeToolbar.isOn(.link(nil), in: model.selection))
            let editor = FakeComposeEditor()
            model.attachEditor(editor)
            let formats: [EditorCommand] = [
                .bold, .bulletList, .strikethrough, .style(.heading1), .font(.georgia), .font(nil), .size(.huge), .colour(.blue),
                .colour(nil), .align(.right), .indent, .outdent, .clearFormatting
            ]
            for format in formats { model.format(format) }
            model.editorSelected(EditorSelection(hasRange: true))
            #expect(model.addLink("example.org/a", text: "ignored"))
            model.editorSelected(EditorSelection())
            #expect(model.addLink("mailto:bo@example.org", text: " Bo "))
            #expect(!model.addLink("javascript:alert(1)", text: ""))
            #expect(editor.applied == formats + [
                .link(URL(string: "https://example.org/a")), .link(URL(string: "mailto:bo@example.org"), text: "Bo")
            ])
            #expect(ComposeToolbar.linkURL(" example.org/path ")?.absoluteString == "https://example.org/path")
            #expect(ComposeToolbar.linkURL("mailto:not an address") == nil && ComposeToolbar.linkURL("localhost") == nil)
            #expect(ComposeToolbar.linkURL("ftp://example.org") == nil && ComposeToolbar.linkURL("") == nil)
        }
        try await step("the size steps from the selection, the link is asked for, and the body takes the focus once the editor is there") {
            let model = try await rig.model()
            let fresh = FakeComposeEditor()
            model.focusBody()
            model.attachEditor(fresh)
            #expect(fresh.focused == 1, "the focus asked for before the editor was there is given once it is")
            model.editorSelected(EditorSelection(size: .large))
            model.stepSize(bigger: true)
            model.stepSize(bigger: false)
            model.editorSelected(EditorSelection(size: .huge))
            model.stepSize(bigger: true)
            model.editorSelected(EditorSelection(size: .small))
            model.stepSize(bigger: false)
            #expect(fresh.applied == [.size(.huge), .size(.normal)])
            #expect(!model.linkAsked)
            model.askForLink()
            #expect(model.linkAsked)
        }
        try await step("the Format menu acts on the message being written, only while the body is, and no two items share a shortcut") {
            let model = try await rig.model()
            let editor = FakeComposeEditor()
            model.attachEditor(editor)
            model.editorSelected(EditorSelection(size: .normal))
            let actions: [FormatMenuAction] = [
                .bold, .italic, .underline, .strikethrough, .bigger, .smaller, .alignLeft, .centre, .alignRight, .indent,
                .outdent, .bulletList, .numberedList, .clearFormatting
            ]
            for action in actions { action.perform(on: model) }
            #expect(editor.applied == [
                .bold, .italic, .underline, .strikethrough, .size(.large), .size(.small), .align(.left), .align(.centre),
                .align(.right), .indent, .outdent, .bulletList, .numberedList, .clearFormatting
            ])
            model.editorFocused(false)
            #expect(!FormatMenuAction.bold.isEnabled(on: model) && !FormatMenuAction.addLink.isEnabled(on: model))
            model.editorFocused(true)
            #expect(FormatMenuAction.bold.isEnabled(on: model) && !FormatMenuAction.outdent.isEnabled(on: model))
            model.editorSelected(EditorSelection(indented: true))
            #expect(FormatMenuAction.outdent.isEnabled(on: model))
            let shortcuts = FormatMenuAction.allCases.compactMap(\.shortcut)
            let keys = shortcuts.map { "\($0.key.character)\($0.modifiers.rawValue)" }
            #expect(Set(keys).count == keys.count)
        }
    }
}

/// Whether something came.
@MainActor private final class Came {
    var yes = false
}
