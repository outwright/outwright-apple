// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// #174: how an attachment is opened follows its bytes and the type it declares, never the name
/// the sender gave it.
@Suite(.serialized) struct AttachmentContentTests {
    static let pdf = Data("%PDF-1.4\n1 0 obj\n<<>>\nendobj\n".utf8)
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])
    static let zip = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0, 0, 0])
    static let machO = Data([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0, 0, 1, 3, 0, 0, 0])
    static let windowsProgram = Data("MZ".utf8) + Data(repeating: 0, count: 60)

    private func attachment(_ name: String, _ type: String, _ data: Data) -> MailAttachmentData {
        MailAttachmentData(name: name, type: type, data: data)
    }

    @Test func aPDFWithoutAnExtensionInItsNameIsShownByQuickLook() throws {
        let invoice = attachment("attachment", "application/pdf", Self.pdf)
        #expect(AttachmentFiles.presentation(invoice) == .quickLook)
        let url = try #require(AttachmentFiles.write(invoice))
        defer { AttachmentFiles.remove(url) }
        #expect(url.pathExtension == "pdf")
        #expect(try Data(contentsOf: url) == Self.pdf)
    }

    @Test func theFileQuickLookGetsHasTheExtensionOfItsVerifiedKindNotTheSenders() throws {
        let sent = attachment("invoice.exe", "application/pdf", Self.pdf)
        let url = try #require(AttachmentFiles.write(sent))
        defer { AttachmentFiles.remove(url) }
        #expect(url.pathExtension == "pdf")
        #expect(url.lastPathComponent.hasPrefix("invoice"))
        let dotted = try #require(AttachmentFiles.write(attachment("report.pdf.", "application/pdf", Self.pdf)))
        defer { AttachmentFiles.remove(dotted) }
        #expect(dotted.pathExtension == "pdf")
    }

    @Test func aProgramNamedAndDeclaredAsAPDFIsNeverShown() {
        for program in [Self.machO, Self.windowsProgram, Data("#!/bin/sh\nrm -rf ~\n".utf8)] {
            let disguised = attachment("invoice.pdf", "application/pdf", program)
            #expect(AttachmentFiles.presentation(disguised) != .quickLook)
            #expect(AttachmentFiles.write(disguised) == nil)
        }
    }

    @Test func aKindThatContradictsTheDeclaredTypeIsNeverShown() {
        #expect(AttachmentFiles.presentation(attachment("a.pdf", "application/pdf", Self.png)) != .quickLook)
        #expect(AttachmentFiles.presentation(attachment("a.png", "image/png", Self.pdf)) != .quickLook)
    }

    @Test func aGenericDeclaredTypeIsAcceptedWhenTheBytesAreASafeKind() {
        #expect(AttachmentFiles.presentation(attachment("scan", "application/octet-stream", Self.pdf)) == .quickLook)
        #expect(AttachmentFiles.presentation(attachment("scan", "", Self.png)) == .quickLook)
        #expect(AttachmentFiles.presentation(attachment("scan", "Application/PDF; name=x", Self.pdf)) == .quickLook)
    }

    @Test func officeFilesAreKnownByTheirContainerAndTheirDeclaredKind() throws {
        let docx = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        let document = attachment("letter", docx, Self.zip)
        #expect(AttachmentFiles.presentation(document) == .quickLook)
        #expect(try #require(AttachmentFiles.write(document)).pathExtension == "docx")
        let renamed = attachment("letter.docx", "application/octet-stream", Self.zip)
        #expect(AttachmentFiles.presentation(renamed) == .quickLook)
        // A bare archive is not a document, and a document type over other bytes is not one either.
        #expect(AttachmentFiles.presentation(attachment("a.zip", "application/zip", Self.zip)) != .quickLook)
        #expect(AttachmentFiles.presentation(attachment("a.docx", docx, Self.machO)) != .quickLook)
    }

    /// A file of no kind Outwright shows is never shown as its text, however much it looks like text:
    /// it is offered to another app.
    @Test func textIsShownAsTextAndOtherBytesAreNotDumpedAsText() {
        #expect(AttachmentFiles.presentation(attachment("notes.txt", "text/plain", Data("Hej då".utf8))) == .quickLook)
        #expect(AttachmentFiles.presentation(attachment("data", "application/x-unknown", Data("a;b\n".utf8))) == .opaque)
        let card = Data("BEGIN:VCARD\r\nFN:Bo\r\nEND:VCARD\r\n".utf8)
        #expect(AttachmentFiles.presentation(attachment("bo.vcf", "text/vcard", card)) == .opaque)
        #expect(AttachmentFiles.presentation(attachment("a.json", "application/json", Data("{}".utf8))) == .opaque)
        #expect(AttachmentFiles.presentation(attachment("blob", "application/x-unknown", Self.machO)) == .opaque)
        #expect(AttachmentFiles.presentation(attachment("blob", "application/pdf", Self.machO)) == .opaque)
    }

    @Test func htmlAndMarkupStayOutOfQuickLookWhateverTheBytes() {
        #expect(AttachmentFiles.presentation(attachment("a", "text/html", Self.pdf)) == .lockedWeb)
        #expect(AttachmentFiles.presentation(attachment("a.svg", "image/svg+xml", Self.pdf)) == .text)
    }

    /// #10: the file Quick Look shows stays until another is opened in the same place; then only
    /// the new one is left there. Another window's file stays while it shows it.
    @Test func testQuickLookKeepsOtherWindowsFiles() throws {
        let window = AttachmentFileScope()
        let other = AttachmentFileScope()
        let theirs = try #require(other.write(attachment("c.pdf", "application/pdf", Self.pdf)))
        let first = try #require(window.write(attachment("a.pdf", "application/pdf", Self.pdf)))
        #expect(FileManager.default.fileExists(atPath: first.path))
        let second = try #require(window.write(attachment("b.pdf", "application/pdf", Self.pdf)))
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
        #expect(FileManager.default.fileExists(atPath: theirs.path))
        window.close()
        other.close()
    }

    /// A decrypted attachment's bytes are on disk only while it is shown or shared: the files the
    /// preview and the share wrote are gone once it closes.
    @Test func testDecryptedAttachmentNeverOnDisk() throws {
        let scope = AttachmentFileScope()
        let shown = try #require(scope.write(attachment("secret.pdf", "application/pdf", Self.pdf)))
        let shared = try scope.writeForSharing(attachment("secret.bin", "application/octet-stream", Data([1, 2, 3])))
        #expect(FileManager.default.fileExists(atPath: shown.path))
        #expect(FileManager.default.fileExists(atPath: shared.path))
        scope.close()
        #expect(!FileManager.default.fileExists(atPath: shown.path))
        #expect(!FileManager.default.fileExists(atPath: shared.path))
        #expect(!FileManager.default.fileExists(atPath: shared.deletingLastPathComponent().path))
    }

    /// A shared file's name in many bytes is cut to what the file system takes, so it is written.
    @Test func testSharedNameCappedInBytes() throws {
        let name = String(repeating: "漢", count: 110) + ".command"
        let url = try AttachmentFiles.writeForSharing(attachment(name, "application/x-sh", Data("#!/bin/sh\n".utf8)))
        defer { AttachmentFiles.remove(url) }
        #expect(url.lastPathComponent.utf8.count <= 255)
        #expect(url.pathExtension == "command")
        #expect(try Data(contentsOf: url) == Data("#!/bin/sh\n".utf8))
    }

    @Test func realFilesWithLooseDeclaredTypesAreStillShown() {
        let latin1 = Data([0x48, 0x65, 0x6A, 0x20, 0x64, 0xE5])
        #expect(AttachmentFiles.presentation(attachment("n.txt", "text/plain; charset=iso-8859-1", latin1)) == .quickLook)
        #expect(AttachmentFiles.presentation(attachment("n.csv", "text/csv", latin1)) == .quickLook)
        let utf16 = Data([0xFF, 0xFE, 0x48, 0x00, 0x69, 0x00])
        #expect(AttachmentFiles.presentation(attachment("n.txt", "text/plain", utf16)) == .quickLook)
        for generic in ["application/x-download", "application/force-download", "application/binary"] {
            #expect(AttachmentFiles.presentation(attachment("faktura", generic, Self.pdf)) == .quickLook, "\(generic)")
        }
        #expect(AttachmentFiles.presentation(attachment("a.xlsx", "application/vnd.ms-excel", Self.zip)) == .quickLook)
        #expect(AttachmentFiles.presentation(attachment("a.doc", "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                                                        Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]))) == .quickLook)
        let android = Data([0, 0, 0, 0x18] + Array("ftypmp42".utf8) + [0, 0, 0, 0])
        #expect(AttachmentFiles.presentation(attachment("rec.m4a", "audio/x-m4a", android)) == .quickLook)
        let mp3 = Data([0xFF, 0xFA, 0x90, 0x00])
        #expect(AttachmentFiles.presentation(attachment("a.mp3", "audio/mpeg", mp3)) == .quickLook)
        #expect(AttachmentFiles.presentation(attachment("a.png", "image/x-png", Self.png)) == .quickLook)
        #expect(AttachmentFiles.presentation(attachment("a.pdf", "application/pdf", Data("\u{FEFF}\n".utf8) + Self.pdf)) == .quickLook)
    }

    @Test func textThatStartsLikeAMagicNumberIsStillText() {
        let text = Data("BM is a prefix of this text, long enough to look like a header".utf8)
        #expect(AttachmentFiles.presentation(attachment("a.txt", "text/plain", text)) == .quickLook)
        // Never taken for a bitmap; a file of no kind shown here, it goes to another app.
        #expect(AttachmentFiles.presentation(attachment("a.bmp", "application/octet-stream", text)) == .opaque)
    }

    @Test func aLongNameInManyBytesIsStillWritten() throws {
        let name = String(repeating: "漢", count: 90) + ".pdf"
        let url = try #require(AttachmentFiles.write(attachment(name, "application/pdf", Self.pdf)))
        defer { AttachmentFiles.remove(url) }
        #expect(url.pathExtension == "pdf")
        #expect(url.lastPathComponent.utf8.count <= 255)
    }

    @Test func htmlWithParametersGoesToTheLockedWebView() {
        #expect(AttachmentFiles.presentation(attachment("attachment", "text/html; charset=utf-8", Data("<p>".utf8))) == .lockedWeb)
    }

    @Test func markupAndHTMLBytesReachQuickLookOnlyAsPlainText() throws {
        let html = Data("<html><script>alert(1)</script></html>".utf8)
        let svg = Data("<svg xmlns='http://www.w3.org/2000/svg' onload='x()'/>".utf8)
        for (type, bytes) in [("text/plain", html), ("application/octet-stream", html), ("text/plain", svg)] {
            let sent = attachment("page.html", type, bytes)
            if type == "text/plain" {
                #expect(AttachmentContent.quickLookExtension(for: sent) == "txt")
            } else {
                #expect(AttachmentContent.quickLookExtension(for: sent) == nil)
            }
        }
    }

    @Test func aFileOfNoSafeKindIsSharedUnderTheSendersNameButNeverOpened() throws {
        let url = try AttachmentFiles.writeForSharing(attachment("setup.command", "application/x-sh", Data("#!/bin/sh\n".utf8)))
        defer { AttachmentFiles.remove(url) }
        #expect(url.lastPathComponent == "setup.command")
        #expect(try Data(contentsOf: url) == Data("#!/bin/sh\n".utf8))
    }
}
