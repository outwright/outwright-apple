// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import AppKit
import CoreServices
import Foundation
import OutwrightClient
import Testing
import UniformTypeIdentifiers

@testable import OutwrightUI

/// An attachment dragged out of a message to the Finder (the Mac): the file promised, as the Finder
/// asks for it.
@MainActor @Suite struct AttachmentDragOutTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("drop-out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// What the Finder does with a promise: asks its name, then for the file in the folder dropped on.
    private func drop(_ promise: AttachmentPromise, in folder: URL) async -> (URL, (any Error)?) {
        let provider = NSFilePromiseProvider(fileType: promise.fileType.identifier, delegate: promise)
        let name = promise.filePromiseProvider(provider, fileNameForType: promise.fileType.identifier)
        let url = folder.appendingPathComponent(name)
        let error: (any Error)? = await withCheckedContinuation { done in
            promise.filePromiseProvider(provider, writePromiseTo: url) { done.resume(returning: $0) }
        }
        return (url, error)
    }

    @Test func anAttachmentDroppedInTheFinderIsQuarantinedAsMail() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = MailAttachmentData(
            name: "Invoice.command", type: "application/octet-stream", data: Data("echo synthetic\n".utf8))
        var loads = 0
        let promise = AttachmentPromise(name: "Invoice.command") {
            loads += 1
            return script
        }
        #expect(loads == 0)
        let (url, error) = await drop(promise, in: folder)
        #expect(error == nil)
        #expect(loads == 1)
        #expect(url.lastPathComponent == "Invoice.command")
        #expect(try Data(contentsOf: url) == script.data)
        // Opened from the Finder, the system asks first, as for any attachment saved from mail.
        #expect(getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
        let values = try url.resourceValues(forKeys: [.quarantinePropertiesKey])
        #expect(values.quarantineProperties?[kLSQuarantineTypeKey as String] as? String
            == kLSQuarantineTypeEmailAttachment as String)
        // Written only where it was dropped: no copy of it is left anywhere else.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Invoice.command"])
    }

    @Test func anAttachmentThatCannotBeReadGivesNoFile() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (url, error) = await drop(AttachmentPromise(name: "gone.pdf") { nil }, in: folder)
        #expect(error != nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aDroppedAttachmentNeverOverwritesAFileThere() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let existing = folder.appendingPathComponent("notes.txt")
        try Data("the owner's own".utf8).write(to: existing)
        let promise = AttachmentPromise(name: "notes.txt") {
            MailAttachmentData(name: "notes.txt", type: "text/plain", data: Data("from mail".utf8))
        }
        let (_, error) = await drop(promise, in: folder)
        #expect(error != nil)
        #expect(try Data(contentsOf: existing) == Data("the owner's own".utf8))
    }
}
#endif
