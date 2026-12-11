// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// Drag and drop in the Mac window: messages onto folders, files onto compose.
@MainActor @Suite struct MacDragDropTests {
    private func folder(_ id: String, account: String = "a1", kind: MailFolderKind = .other) -> MailFolder {
        MailFolder(id: id, account: account, name: id, kind: kind)
    }

    @Test func dropOnTheSameFolderDoesNothing() {
        let drag = MessageDrag(account: "a1", ids: ["m1", "m2"], folders: ["inbox", "inbox"])
        #expect(MacDrop.decide(drag, onto: folder("inbox", kind: .inbox)) == .refuse)
        // Some already there: only the others move, none twice.
        let mixed = MessageDrag(account: "a1", ids: ["m1", "m2"], folders: ["inbox", "work"])
        #expect(MacDrop.decide(mixed, onto: folder("work")) == .move(["m1"], to: "work"))
    }

    @Test func dropOnAFolderMovesAllSelectedWithOneUndo() async throws {
        var account = ""
        var first = ""
        var second = ""
        var receipts = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            receipts = await mail.addFolder(account, "Receipts")
            first = await mail.add(account)
            second = await mail.add(account)
        }
        let defaults = try #require(UserDefaults(suiteName: "mac-drop-\(UUID().uuidString)"))
        let inbox = InboxModel(app: world.app, scope: .allAccounts, defaults: defaults)
        await inbox.settled()
        let selection = MacMailSelection()
        selection.rowsChanged(inbox.sections.flatMap(\.rows))
        selection.rows = [first, second]
        let commands = MacMailCommands(app: world.app, inbox: inbox, selection: selection)
        let drag = try #require(commands.drag([first]))
        // Dragging a chosen row takes every chosen row along.
        #expect(Set(drag.ids) == [first, second])
        let target = try #require(world.app.engineFolders.first { $0.id == receipts })
        #expect(commands.drop(drag, onto: target))
        await inbox.settled()
        #expect(!inbox.shows(first) && !inbox.shows(second))
        // One batch, so one Undo brings both back.
        #expect(world.app.pendingMail.current?.hidden.isSuperset(of: [first, second]) == true)
        world.app.pendingMail.undo()
        try await world.until { inbox.shows(first) && inbox.shows(second) }
        #expect(inbox.shows(first) && inbox.shows(second))
        #expect(await world.mail.message(first)?.folder == world.mail.folder(account, .inbox))
    }

    @Test func dropOnAFolderThatRefusesMailIsRefused() {
        let drag = MessageDrag(account: "a1", ids: ["m1"], folders: ["inbox"])
        // Another account's folder: mail moves within its own account.
        #expect(MacDrop.decide(drag, onto: folder("work", account: "a2")) == .refuse)
        // Junk takes mail like any folder.
        #expect(MacDrop.decide(drag, onto: folder("junk", kind: .junk)) == .move(["m1"], to: "junk"))
        // A drag that is not whole (an id without its folder) moves nothing.
        let broken = MessageDrag(account: "a1", ids: ["m1", "m2"], folders: ["inbox"])
        #expect(MacDrop.decide(broken, onto: folder("work")) == .refuse)
        #expect(MacDrop.decide(MessageDrag(account: "a1", ids: [], folders: []), onto: folder("work")) == .refuse)
    }

    @Test func aDroppedDirectoryOrSymlinkOrEmptyFileIsRefused() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: file)
        let empty = base.appendingPathComponent("empty.txt")
        try Data().write(to: empty)
        let directory = base.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = base.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let missing = base.appendingPathComponent("gone.txt")
        let sorted = MacDrop.files([file, empty, directory, link, missing])
        #expect(sorted.accepted == [file])
        #expect(sorted.refused == 4)
    }

    @Test func aDroppedHugeFileIsCappedByTheAttachmentRules() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let huge = base.appendingPathComponent("huge.bin")
        // Past the 25 MB of attachments a message takes, without writing it all: a sparse file.
        FileManager.default.createFile(atPath: huge.path, contents: nil)
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: 40 << 20)
        try handle.close()
        let small = base.appendingPathComponent("small.txt")
        try Data("hello".utf8).write(to: small)
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        let failures = await MacDrop.attach([huge, small], to: model)
        #expect(failures.tooLarge == 1)
        #expect(model.attachments.map(\.name) == ["small.txt"])
    }

    @Test func aWebLinkDroppedOnComposeIsNotAFileThatFailed() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: file)
        let link = try #require(URL(string: "https://example.org/page"))
        let rig = try await ComposeRig.make()
        let model = try await rig.model()
        // A link alone (dragged from a browser): not compose's to take, and nothing said about it.
        #expect(!ComposeModel.holdsFiles([link]))
        #expect(ComposeModel.holdsFiles([link, file]))
        let alone = await MacDrop.attach([link], to: model)
        #expect(alone.unreadable == 0)
        #expect(alone.isEmpty)
        // A link among files: the files are attached, the link counts as no failure.
        let mixed = await MacDrop.attach([link, file], to: model)
        #expect(mixed.isEmpty)
        #expect(model.attachments.map(\.name) == ["note.txt"])
    }

    @Test func aDraggedAddressDropsAsOneRecipient() {
        let names = ["Bo Ek", "Ek, Bo", "Bo \"the boss\" Ek", "Bo <boss@example.org>", "Bo\nEk", "Bo; Ek", "", nil]
        for name in names {
            let address = MailAddress(name: name, email: "bo@example.org")
            let dropped = RecipientParser.dropped([DraggableAddress.text(address)], as: MailAddress.self)
            #expect(dropped.map(\.email) == ["bo@example.org"], "\(String(describing: name))")
            // The name read back is the one dragged, or none: never a piece of it.
            let back = dropped.first?.name
            #expect(back == nil || back == name, "\(String(describing: name))")
        }
        // A plain name comes along with the address.
        let plain = RecipientParser.dropped(
            [DraggableAddress.text(MailAddress(name: "Bo Ek", email: "bo@example.org"))], as: MailAddress.self)
        #expect(plain.first?.name == "Bo Ek")
    }

    @Test func textDroppedOnARecipientLineAddsTheAddressesInIt() {
        let several = RecipientParser.dropped(["Bo Ek <bo@example.org>", "cy@example.org; dana@example.org"],
            as: MailAddress.self)
        #expect(several.map(\.email) == ["bo@example.org", "cy@example.org", "dana@example.org"])
        // Text with no address in it adds no one (and the drop is refused).
        #expect(RecipientParser.dropped(["see you at lunch"], as: MailAddress.self).isEmpty)
        #expect(RecipientParser.dropped([], as: MailAddress.self).isEmpty)
    }

    @Test func aMessageDragCarriesIdsAndNoContent() throws {
        let drag = MessageDrag(account: "a1", ids: ["m1"], folders: ["inbox"])
        let encoded = try JSONEncoder().encode(drag)
        let fields = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(fields.keys) == ["account", "ids", "folders"])
        #expect(try JSONDecoder().decode(MessageDrag.self, from: encoded) == drag)
    }
}
#endif
