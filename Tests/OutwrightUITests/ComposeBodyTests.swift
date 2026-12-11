// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import ImageIO
import Observation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import OutwrightUI

/// The owner's part as the compose model keeps it from the editor: its pictures and files, its
/// signature, and when it counts as changed.
@MainActor @Suite struct ComposeBodyTests {
    nonisolated static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==") ?? Data()

    /// A draft holding a picture its text shows (named with an entity in the address) and a file
    /// with a content id its text never named, as another client may keep one.
    private func draftWithTwoParts() async throws -> (ComposeRig, ComposeModel) {
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", [
                "account": .string("a1"), "to": addressesJSON("bo@example.org"), "text": .string("Titta"),
                "html": .string("<div>Titta</div><img src=\"cid:pic1&#64;example.org\">"),
                "files": .array([
                    .object([
                        "index": .number(1), "name": .string("pic.png"), "type": .string("image/png"),
                        "size": .number(3), "content_id": .string("pic1@example.org")
                    ]),
                    .object([
                        "index": .number(2), "name": .string("other.bin"), "type": .string("application/octet-stream"),
                        "size": .number(3), "content_id": .string("other@example.org")
                    ])
                ])
            ])
            await writing.setFile(1, name: "pic.png", type: "image/png", data: Data([1, 2, 3]))
            await writing.setFile(2, name: "other.bin", data: Data([4, 5, 6]))
        }
        return (rig, try await rig.model(.draft("m6")))
    }

    private func sentContentIDs(_ rig: ComposeRig) async throws -> [String?] {
        let write = try #require(await rig.writes().last)
        let files = try #require(write["attachments"]?.data(using: .utf8))
        let list = try #require(try JSONSerialization.jsonObject(with: files) as? [[String: String]])
        return list.map { $0["content_id"] }
    }

    // MARK: - Files and pictures

    /// Only a picture the text named and no longer does is left out; a file whose content id the
    /// text never named goes, whatever is edited.
    @Test func aDraftsFileTheTextNeverNamedIsKept() async throws {
        let (rig, model) = try await draftWithTwoParts()
        model.typed("<div>Hej</div><div>Titta</div><img src=\"cid:pic1&#64;example.org\">")
        try await model.keep()
        #expect(try await sentContentIDs(rig) == ["pic1@example.org", "other@example.org"])
        model.typed("<div>Hej</div>")
        try await model.send()
        #expect(try await sentContentIDs(rig) == ["other@example.org"])
    }

    /// A picture taken out of the text no longer counts against the room for files: it doesn't go.
    @Test func aPictureTakenOutOfTheTextLeavesItsRoom() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model(limit: 1_000)
        let picture = MailAttachmentData(name: "a.png", type: "image/png", data: Data(repeating: 1, count: 800))
        let id = try #require(model.attachInline(picture))
        model.typed(#"<div>Hej <img src="cid:\#(id)"></div>"#)
        #expect(!model.attach(MailAttachmentData(name: "b.pdf", type: "application/pdf", data: Data(count: 500))))
        model.typed("<div>Hej</div>")
        #expect(model.attach(MailAttachmentData(name: "b.pdf", type: "application/pdf", data: Data(count: 500))))
    }

    /// A picture shown in the text is no chip: the chips are the files the text doesn't show.
    @Test func aPictureInTheTextIsNoChip() async throws {
        let (_, model) = try await draftWithTwoParts()
        #expect(model.chips.map { model.attachments[$0].name } == ["other.bin"])
        let editor = FakeComposeEditor()
        model.editor = editor
        #expect(model.attachShot(Data([0xFF, 0xD8, 1]), at: Date()) == nil)
        #expect(model.chips.map { model.attachments[$0].name } == ["other.bin"])
        #expect(model.attach(MailAttachmentData(name: "a.pdf", type: "application/pdf", data: Data([1]))))
        #expect(model.chips.map { model.attachments[$0].name } == ["other.bin", "a.pdf"])
        #expect(editor.pictures.count == 1)
    }

    /// Each picture pasted is taken on its own: one that is no picture is left out and said, the
    /// rest go in; a kind not every reader shows goes as JPEG.
    @Test func pastedPicturesAreTakenOneByOne() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        let tiff = try #require(Self.picture(.tiff))
        let ids = await model.editorPasted(
            [.init(type: "image/png", data: Data([1, 2, 3])), .init(type: "image/png", data: Self.png),
             .init(type: "image/tiff", data: tiff)],
            failed: ComposeModel.AttachFailures())
        #expect(ids.count == 3)
        #expect(ids[0] == nil && ids[1] != nil && ids[2] != nil)
        #expect(model.attachments.map(\.type) == ["image/png", "image/jpeg"])
        #expect(model.attachments.compactMap(\.contentID) == ids.compactMap { $0 })
        #expect(model.takeEditorFailures().unreadable == 1)
    }

    /// A picture past the room left is said too, as a file too large.
    @Test func aPastedPictureTooLargeIsSaid() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model(limit: Self.png.count + 10)
        let ids = await model.editorPasted(
            [.init(type: "image/png", data: Self.png), .init(type: "image/png", data: Self.png)],
            failed: ComposeModel.AttachFailures(pastTheLimit: 2))
        #expect(ids.map { $0 != nil } == [true, false])
        let failed = model.takeEditorFailures()
        #expect(failed.tooLarge == 1 && failed.pastTheLimit == 2)
        #expect(model.takeEditorFailures().isEmpty)
    }

    /// Files dropped in the text that are no pictures are attached; those the editor could not
    /// take are said.
    @Test func droppedFilesAreAttached() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        await model.editorDropped(
            [.init(name: "a.pdf", type: "application/pdf", data: Data([1, 2]))],
            failed: ComposeModel.AttachFailures(tooLarge: 1))
        #expect(model.attachments.map(\.name) == ["a.pdf"])
        #expect(model.attachments.first?.contentID == nil)
        #expect(model.takeEditorFailures().tooLarge == 1)
    }

    /// A picture from the web pasted while such pictures don't show is fetched by the app and goes
    /// in as the message's own; one that can't be had is left out and said.
    @Test func aPastedRemotePictureIsFetched() async throws {
        let cookies = Mutex<[String]>([])
        let server = FakeHTTPServer { request in
            if let cookie = request.headers["cookie"] { cookies.withLock { $0.append(cookie) } }
            return request.path == "/a.png"
                ? FakeHTTPResponse(status: 200, body: Self.png, headers: ["Content-Type": "image/png", "Set-Cookie": "x=1"])
                : FakeHTTPResponse(status: 404)
        }
        let port = try await server.start()
        defer { server.stop() }
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        let urls = try ["http://127.0.0.1:\(port)/a.png", "http://127.0.0.1:\(port)/b.png", "ftp://127.0.0.1/c.png",
                        "http://127.0.0.1:\(port)/a.png"]
            .map { try #require(URL(string: $0)) }
        let ids = await model.editorFetched(urls)
        #expect(ids.map { $0 != nil } == [true, false, false, true])
        #expect(model.attachments.first?.data == Self.png)
        #expect(model.takeEditorFailures().unreadable == 2)
        #expect(cookies.withLock { $0 }.isEmpty)
    }

    // MARK: - Signature

    /// A message that started with no signature gets the one chosen, at its end.
    @Test func aSignatureIsAddedWhenTheMessageStartedWithout() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("new", ["account": .string("a1"), "text": .string("\n\n"), "html": .string("<div><br></div>")])
            await writing.setSignature("Info I", for: "a1|info@example.org")
        }
        let model = try await rig.model(.new, accounts: [ComposeFromTests.anna], accountInView: "a1")
        let editor = FakeComposeEditor()
        model.editor = editor
        model.choose(ComposeSender(account: "a1", address: "info@example.org"))
        await model.signatureSwap?.value
        #expect(editor.signatures.count == 1)
        #expect(editor.added == [true])
    }

    /// A signature added after the start, which the owner then removed, is not added again when
    /// another sender is chosen.
    @Test func aSignatureAddedThenRemovedIsNotPutBack() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("new", ["account": .string("a1"), "text": .string("\n\n"), "html": .string("<div><br></div>")])
            await writing.setSignature("Info I", for: "a1|info@example.org")
            await writing.setSignature("Sales S", for: "a1|sales@example.org")
        }
        let model = try await rig.model(.new, accounts: [ComposeFromTests.anna], accountInView: "a1")
        let editor = FakeComposeEditor()
        model.editor = editor
        model.choose(ComposeSender(account: "a1", address: "info@example.org"))
        await model.signatureSwap?.value
        model.choose(ComposeSender(account: "a1", address: "sales@example.org"))
        await model.signatureSwap?.value
        #expect(editor.added == [true, false])
    }

    /// A message that started with one, which the owner removed, gets none back.
    @Test func aSignatureRemovedIsNotPutBack() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("new", [
                "account": .string("a1"), "text": .string("\n\nAnna A\n"), "signature": .string("Anna A"),
                "html": .string("<div><br></div><div id=\"Signature\">Anna A</div>")
            ])
            await writing.setSignature("Info I", for: "a1|info@example.org")
        }
        let model = try await rig.model(.new, accounts: [ComposeFromTests.anna], accountInView: "a1")
        let editor = FakeComposeEditor()
        model.editor = editor
        model.choose(ComposeSender(account: "a1", address: "info@example.org"))
        await model.signatureSwap?.value
        #expect(editor.added == [false])
    }

    // MARK: - Changes

    /// The first keystroke counts at once, before the body is reported: a swipe right after it asks.
    @Test func theFirstKeystrokeCountsAtOnce() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        #expect(!model.hasChanges)
        model.editorEdited()
        #expect(model.hasChanges)
    }

    /// A body reported again as it was kept is no change.
    @Test func aBodyAsKeptIsNoChange() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.typed("<div>Hej</div>")
        try await model.keep()
        #expect(!model.hasChanges)
        model.typed("<div>Hej</div>")
        #expect(!model.hasChanges)
        model.typed("<div>Hej Bo</div>")
        #expect(model.hasChanges)
    }

    /// A report while the owner types changes nothing the screen draws: the body itself is not
    /// observed, and what it decides is set only when it changes.
    @Test func aReportDoesNotRedrawTheScreen() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        model.typed("<div>H</div>")
        let redrawn = Mutex(false)
        withObservationTracking {
            _ = model.hasChanges
            _ = model.chips
            _ = model.hasContent
            _ = model.attachments
            _ = model.bodyHTML
        } onChange: {
            redrawn.withLock { $0 = true }
        }
        model.typed("<div>He</div>")
        model.editorEdited()
        #expect(!redrawn.withLock { $0 })
    }

    /// A picture of the kind given, 2 by 2 pixels.
    static func picture(_ type: UTType) -> Data? {
        let pixels: [UInt8] = Array(repeating: 200, count: 16)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
            let image = CGImage(
                width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}
