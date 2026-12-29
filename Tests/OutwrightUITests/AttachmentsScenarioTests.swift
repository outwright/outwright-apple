// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

#if os(macOS)
import AppKit
import CoreServices
import SwiftUI
#endif

/// An attachment from the owner's tap to the file on disk: how it is presented (by its bytes and
/// the type it declares, never the name the sender gave it), the file written for the viewer or
/// the share, a file read from the owner's disk, dragged out to the Finder, and a message attached
/// to another opened as a message.
@MainActor @Suite struct AttachmentsScenarioTests {
    private let pdf = Data("%PDF-1.4\n1 0 obj\n<<>>\nendobj\n".utf8)
    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])
    private let zip = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0, 0, 0])
    private let machO = Data([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0, 0, 1, 3, 0, 0, 0])
    private let source = Data("From: bo@example.org\r\nSubject: Hi\r\nContent-Type: text/plain\r\n\r\nHello\r\n".utf8)

    private func attachment(_ name: String, _ type: String, _ data: Data) -> MailAttachmentData {
        MailAttachmentData(name: name, type: type, data: data)
    }

    private func presentation(_ name: String, _ type: String, _ data: Data) -> AttachmentFiles.Presentation {
        AttachmentFiles.presentation(attachment(name, type, data))
    }

    private func file(_ bytes: Int, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("reader-\(UUID().uuidString).bin")
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }

    @Test(.scenario) func anAttachmentThroughItsLife() async throws {
        let docx = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("attachments-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        try await step("a file is shown by its bytes and declared type: a PDF without an extension, a generic type with safe bytes") {
            #expect(presentation("attachment", "application/pdf", pdf) == .quickLook)
            #expect(presentation("scan", "application/octet-stream", pdf) == .quickLook)
            #expect(presentation("scan", "", png) == .quickLook)
            #expect(presentation("scan", "Application/PDF; name=x", pdf) == .quickLook)
            #expect(presentation("faktura", "application/x-download", pdf) == .quickLook)
            #expect(presentation("letter", docx, zip) == .quickLook)
            #expect(presentation("letter.docx", "application/octet-stream", zip) == .quickLook)
            #expect(presentation("a.png", "image/x-png", png) == .quickLook)
            let latin1 = Data([0x48, 0x65, 0x6A, 0x20, 0x64, 0xE5])
            #expect(presentation("n.txt", "text/plain; charset=iso-8859-1", latin1) == .quickLook)
            #expect(presentation("n.txt", "text/plain", Data([0xFF, 0xFE, 0x48, 0x00, 0x69, 0x00])) == .quickLook)
            #expect(presentation("notes.txt", "text/plain", Data("Hej då".utf8)) == .quickLook)
        }
        try await step("a file whose bytes contradict what it says is never shown, a program least of all") {
            for program in [machO, Data("MZ".utf8) + Data(repeating: 0, count: 60), Data("#!/bin/sh\nrm -rf ~\n".utf8)] {
                let disguised = attachment("invoice.pdf", "application/pdf", program)
                #expect(AttachmentFiles.presentation(disguised) != .quickLook)
                #expect(AttachmentFiles.write(disguised) == nil)
            }
            #expect(presentation("a.pdf", "application/pdf", png) != .quickLook)
            #expect(presentation("a.png", "image/png", pdf) != .quickLook)
            #expect(presentation("a.zip", "application/zip", zip) != .quickLook, "a bare archive is not a document")
            #expect(presentation("a.docx", docx, machO) != .quickLook)
        }
        try await step("a kind not shown is offered to another app, never dumped as text however much it looks like it") {
            #expect(presentation("data", "application/x-unknown", Data("a;b\n".utf8)) == .opaque)
            let card = Data("BEGIN:VCARD\r\nFN:Bo\r\nEND:VCARD\r\n".utf8)
            #expect(presentation("bo.vcf", "text/vcard", card) == .opaque)
            #expect(presentation("a.json", "application/json", Data("{}".utf8)) == .opaque)
            #expect(presentation("blob", "application/pdf", machO) == .opaque)
            let text = Data("BM is a prefix of this text, long enough to look like a header".utf8)
            #expect(presentation("a.txt", "text/plain", text) == .quickLook)
            #expect(presentation("a.bmp", "application/octet-stream", text) == .opaque, "never taken for a bitmap")
        }
        try await step("HTML never reaches Quick Look: by name or type it goes to the locked view, markup as plain text") {
            #expect(presentation("a", "text/html", pdf) == .lockedWeb)
            #expect(presentation("attachment", "text/html; charset=utf-8", Data("<p>".utf8)) == .lockedWeb)
            for name in ["a.HTM", "a.shtml", "x.html ", "PAGE.HTML"] {
                #expect(presentation(name, "application/octet-stream", pdf) == .lockedWeb, "\(name)")
            }
            let long = String(repeating: "a", count: 115) + ".html" + String(repeating: "b", count: 20) + ".pdf"
            #expect(presentation(long, "application/octet-stream", pdf) == .lockedWeb, "what Quick Look would be handed decides")
            #expect(presentation("r.pdf", "text/html", pdf) == .lockedWeb)
            #expect(presentation("a.svg", "image/svg+xml", pdf) == .text)
            #expect(presentation("feed.xml", "application/xml", pdf) == .text)
            let html = Data("<html><script>alert(1)</script></html>".utf8)
            #expect(AttachmentContent.quickLookExtension(for: attachment("page.html", "text/plain", html)) == "txt")
            #expect(AttachmentContent.quickLookExtension(for: attachment("page.html", "application/octet-stream", html)) == nil)
        }
        try await step("the file written for the viewer takes the extension of its verified kind, not the sender's, and a long name fits") {
            let invoice = try #require(AttachmentFiles.write(attachment("attachment", "application/pdf", pdf)))
            defer { AttachmentFiles.remove(invoice) }
            #expect(invoice.pathExtension == "pdf")
            #expect(try Data(contentsOf: invoice) == pdf)
            let sent = try #require(AttachmentFiles.write(attachment("invoice.exe", "application/pdf", pdf)))
            defer { AttachmentFiles.remove(sent) }
            #expect(sent.pathExtension == "pdf" && sent.lastPathComponent.hasPrefix("invoice"))
            let office = try #require(AttachmentFiles.write(attachment("letter", docx, zip)))
            defer { AttachmentFiles.remove(office) }
            #expect(office.pathExtension == "docx")
            let long = try #require(AttachmentFiles.write(attachment(String(repeating: "漢", count: 90) + ".pdf", "application/pdf", pdf)))
            defer { AttachmentFiles.remove(long) }
            #expect(long.pathExtension == "pdf" && long.lastPathComponent.utf8.count <= 255)
        }
        try await step("a file for sharing keeps the sender's name, cut to what the file system takes, and is never opened") {
            let script = Data("#!/bin/sh\n".utf8)
            let shared = try AttachmentFiles.writeForSharing(attachment("setup.command", "application/x-sh", script))
            defer { AttachmentFiles.remove(shared) }
            #expect(shared.lastPathComponent == "setup.command")
            #expect(try Data(contentsOf: shared) == script)
            let name = String(repeating: "漢", count: 110) + ".command"
            let cut = try AttachmentFiles.writeForSharing(attachment(name, "application/x-sh", script))
            defer { AttachmentFiles.remove(cut) }
            #expect(cut.lastPathComponent.utf8.count <= 255 && cut.pathExtension == "command")
        }
        try await step("a window's file stays until another is opened in the same place, other windows' files stay, and closing leaves nothing") {
            let window = AttachmentFileScope()
            let other = AttachmentFileScope()
            let theirs = try #require(other.write(attachment("c.pdf", "application/pdf", pdf)))
            let first = try #require(window.write(attachment("a.pdf", "application/pdf", pdf)))
            #expect(FileManager.default.fileExists(atPath: first.path))
            let second = try #require(window.write(attachment("b.pdf", "application/pdf", pdf)))
            #expect(!FileManager.default.fileExists(atPath: first.path))
            #expect(FileManager.default.fileExists(atPath: second.path) && FileManager.default.fileExists(atPath: theirs.path))
            let shared = try window.writeForSharing(attachment("secret.bin", "application/octet-stream", Data([1, 2, 3])))
            #expect(FileManager.default.fileExists(atPath: shared.path))
            window.close()
            #expect(!FileManager.default.fileExists(atPath: second.path), "a decrypted file is on disk only while shown")
            #expect(!FileManager.default.fileExists(atPath: shared.deletingLastPathComponent().path))
            #expect(FileManager.default.fileExists(atPath: theirs.path))
            other.close()
        }
        try await step("a file picked from the disk is read whole within the limit, too large past it, empty or unreadable told apart") {
            let url = try file(100, in: folder)
            #expect(AttachmentReader.read(url, limit: 100) == .read(Data(repeating: 0x41, count: 100)))
            #expect(AttachmentReader.read(url, limit: 99) == .tooLarge)
            #expect(AttachmentReader.read(url, limit: 0) == .tooLarge)
            #expect(AttachmentReader.read(url, limit: -5) == .tooLarge)
            #expect(AttachmentReader.read(try file(0, in: folder), limit: 100) == .read(Data()))
            #expect(AttachmentReader.read(folder.appendingPathComponent("missing"), limit: 100) == .unreadable)
        }
        #if os(macOS)
        try await step("dragged to the Finder the file is written where it was dropped, quarantined as mail, never over a file there") {
            let drops = folder.appendingPathComponent("drops")
            try FileManager.default.createDirectory(at: drops, withIntermediateDirectories: true)
            /// What the Finder does with a promise: asks its name, then for the file in the folder dropped on.
            @MainActor func drop(_ promise: AttachmentPromise) async -> (URL, (any Error)?) {
                let provider = NSFilePromiseProvider(fileType: promise.fileType.identifier, delegate: promise)
                let name = promise.filePromiseProvider(provider, fileNameForType: promise.fileType.identifier)
                let url = drops.appendingPathComponent(name)
                let error: (any Error)? = await withCheckedContinuation { done in
                    promise.filePromiseProvider(provider, writePromiseTo: url) { done.resume(returning: $0) }
                }
                return (url, error)
            }
            let script = attachment("Invoice.command", "application/octet-stream", Data("echo synthetic\n".utf8))
            var loads = 0
            let promise = AttachmentPromise(name: "Invoice.command") {
                loads += 1
                return script
            }
            #expect(loads == 0, "nothing is read until the Finder asks")
            let (url, error) = await drop(promise)
            #expect(error == nil && loads == 1)
            #expect(try Data(contentsOf: url) == script.data)
            #expect(getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
            let values = try url.resourceValues(forKeys: [.quarantinePropertiesKey])
            #expect(values.quarantineProperties?[kLSQuarantineTypeKey as String] as? String
                == kLSQuarantineTypeEmailAttachment as String)
            #expect(try FileManager.default.contentsOfDirectory(atPath: drops.path) == ["Invoice.command"])
            let (gone, failed) = await drop(AttachmentPromise(name: "gone.pdf") { nil })
            #expect(failed != nil && !FileManager.default.fileExists(atPath: gone.path))
            let existing = drops.appendingPathComponent("notes.txt")
            try Data("the owner's own".utf8).write(to: existing)
            let (_, refused) = await drop(AttachmentPromise(name: "notes.txt") {
                MailAttachmentData(name: "notes.txt", type: "text/plain", data: Data("from mail".utf8))
            })
            #expect(refused != nil)
            #expect(try Data(contentsOf: existing) == Data("the owner's own".utf8))
        }
        #endif
        try await step("an attached message is known as a message by its type or its .eml name, with or without its bytes") {
            #expect(presentation("Årets julkalender.eml", "message/rfc822", source) == .message)
            #expect(presentation("x", "Message/Global; charset=utf-8", source) == .message)
            #expect(presentation("calendar.EML", "application/octet-stream", source) == .message)
            #expect(presentation("notes.eml", "text/plain", Data("Hello".utf8)) == .quickLook, "a type that says what the bytes are wins")
            #expect(AttachmentFiles.isMessage(name: "a.eml", type: "message/rfc822"))
            #expect(AttachmentFiles.isMessage(name: "a.eml", type: ""))
            #expect(!AttachmentFiles.isMessage(name: "a.pdf", type: "application/pdf"))
            #expect(!AttachmentFiles.isMessage(name: "a.eml", type: "application/pdf"))
            let long = String(repeating: "x", count: 300) + ".eml"
            #expect(AttachmentFiles.isMessage(name: long, type: "application/octet-stream"))
        }
        var carrier = ""
        var broken = ""
        var bare = ""
        var certificate = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("jk@example.org")
            carrier = await mail.add(account, subject: "Fwd: calendar")
            await mail.setBody(carrier, FakeMailEngine.Body(parts: [
                FakeMailEngine.Part(name: "calendar.eml", type: "message/rfc822", data: source)
            ]))
            await mail.setBody(carrier + ".0", FakeMailEngine.Body(
                text: "The calendar", html: #"<p>The calendar <img src="cid:logo@x"></p>"#, parts: [
                    FakeMailEngine.Part(name: "logo.png", type: "image/png", data: png, contentID: "<logo@x>"),
                    FakeMailEngine.Part(name: "first.eml", type: "message/rfc822", data: source)
                ], subject: "Årets julkalender"))
            broken = await mail.add(account, subject: "Fwd: broken")
            await mail.setBody(broken, FakeMailEngine.Body(parts: [
                FakeMailEngine.Part(name: "broken.eml", type: "message/rfc822", data: Data("no header".utf8))
            ]))
            bare = await mail.add(account, subject: "Fwd: nothing")
            certificate = await mail.add(account, subject: "Your certificate")
            await mail.setBody(certificate, FakeMailEngine.Body(parts: [
                FakeMailEngine.Part(name: "a.p12", type: "text/plain", data: Data("not really a p12".utf8))
            ]))
        }
        defer { world.close() }
        #if os(macOS)
        try await step("a module's action is on an attachment's menu once its bytes are in, as a right click shows") {
            let list = NSHostingView(rootView: AttachmentList(
                message: certificate, attachments: [MailPart(index: 0, name: "a.p12", type: "text/plain", size: 16)],
                actions: [OfferedForAll()], account: nil
            ).environment(world.app))
            let window = NSWindow(
                contentRect: NSRect(x: 100, y: 100, width: 400, height: 120), styleMask: [.titled],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = list
            defer { window.close() }
            try await waitUntilAsync("the bytes fetched for the menu") {
                await world.engine.commands.contains { $0.command == "mail.attachment" }
            }
            try await waitUntil("the attachment's menu offers the module's action") {
                list.layoutSubtreeIfNeeded()
                return Self.rightClickMenu(in: list)?.items.contains { $0.title == "Offered" } == true
            }
        }
        #endif
        try await step("an attached message opens from the engine with the pictures its HTML shows, its own files listed under its id") {
            let model = AttachedMessageModel(app: world.app, message: carrier, index: 0)
            await model.open()
            #expect(!model.failed)
            #expect(model.message?.subject == "Årets julkalender")
            #expect(model.message?.id == carrier + ".0")
            #expect(model.content?.pictures[CIDSchemeHandler.normalize("logo@x")]?.data == png)
            #expect(model.content?.files.map(\.name) == ["first.eml"])
        }
        try await step("one the engine cannot give fails, one it cannot read is offered as a file to share with its bytes") {
            let none = AttachedMessageModel(app: world.app, message: bare, index: 3)
            await none.open()
            #expect(none.failed && none.message == nil)
            let unreadable = AttachedMessageModel(app: world.app, message: broken, index: 0)
            await unreadable.open()
            #expect(unreadable.failed)
            #expect(unreadable.file?.name == "broken.eml" && unreadable.file?.data == Data("no header".utf8))
        }
    }
}

#if os(macOS)
extension AttachmentsScenarioTests {
    /// The menu a right click at the middle of `view` brings up: the one the view under it, or a view
    /// it sits in, gives for the click.
    static func rightClickMenu(in view: NSView) -> NSMenu? {
        guard let window = view.window else { return nil }
        let middle = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        guard let click = NSEvent.mouseEvent(
            with: .rightMouseDown, location: middle, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { return nil }
        var under = view.hitTest(view.convert(middle, from: nil))
        while let current = under {
            if let menu = current.menu(for: click) { return menu }
            under = current.superview
        }
        return nil
    }
}

/// A module that offers its action on every attachment whose bytes it is given.
@MainActor private final class OfferedForAll: AttachmentAction {
    func action(for part: MailPart, data: MailAttachmentData, account: EngineAccount?) -> AttachmentActionItem? {
        AttachmentActionItem(title: Text(verbatim: "Offered"), systemImage: "star") { AnyView(EmptyView()) }
    }
}
#endif
