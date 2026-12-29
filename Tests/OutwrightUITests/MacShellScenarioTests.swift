// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

#if os(macOS)
    import AppKit
    import Foundation
    import OutwrightClient
    import OutwrightClientFakes
    import SwiftUI
    import Synchronization
    import Testing

    @testable import OutwrightUI

    private func row(_ id: String, thread: String? = nil, folder: String = "inbox", account: String = "a1", unread: Bool = false) -> MailRow {
        MailRow(
            id: id, thread: thread ?? "t-\(id)", account: account, folder: folder,
            date: Date(timeIntervalSince1970: 1_800_000_000), from: MailAddress(email: "bo@example.org"), unread: unread)
    }

    @MainActor private final class FakePage: NSResponder, MacTypingResponder {
        let typing: Bool
        var typed: [NSEvent] = []

        init(typing: Bool) {
            self.typing = typing
            super.init()
        }

        required init?(coder: NSCoder) { nil }

        func whenTyping(_ event: NSEvent, otherwise: @escaping @MainActor () -> Void) {
            if typing { typed.append(event) } else { otherwise() }
        }
    }

    @MainActor private final class DrawnParts { var parts: Set<SettingsPart> = [] }

    @MainActor private final class DrawnSection: SettingsSection {
        let part: SettingsPart
        let drawn: DrawnParts
        init(part: SettingsPart, drawn: DrawnParts) {
            self.part = part
            self.drawn = drawn
        }
        var settingsPart: SettingsPart { part }
        func section() -> AnyView {
            AnyView(Section { Text(verbatim: "module") }.onAppear { [drawn, part] in drawn.parts.insert(part) })
        }
    }

    /// The Mac's mail list and what the keys, menus, toolbar and drops do to it, over one mailbox:
    /// the selection, the commands the menu keys give, drag and drop, copy, undo, the toolbar and
    /// the search field.
    @MainActor @Suite struct MacShellScenarioTests {
        @Test(.scenario) func theMailListOnTheMac() async throws {
            var made: (account: String, messages: [String], receipts: String) = ("", [], "")
            let world = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
                let anna = await mail.addAccount("anna@example.org")
                made.account = anna
                made.messages = [await mail.add(anna, unread: false), await mail.add(anna), await mail.add(anna, flagged: true)]
                for _ in 0..<5 { made.messages.append(await mail.add(anna)) }
                made.receipts = await mail.addFolder(anna, "Receipts")
            }
            defer { world.close() }
            let (account, messages, receipts) = made
            let app = world.app
            let inbox = InboxModel(app: app, scope: .allAccounts, defaults: freshDefaults())
            await inbox.settled()
            let selection = MacMailSelection()
            selection.rowsChanged(inbox.sections.flatMap(\.rows))
            let commands = MacMailCommands(app: app, inbox: inbox, selection: selection)

            try await step("a row is chosen, several are chosen, and the chosen conversation follows the list as rows come and go") {
                let rows = [row("a"), row("b"), row("c"), row("d")]
                let model = MacMailSelection()
                model.rowsChanged(rows)
                model.rows = ["b"]
                #expect(model.conversation == "b")
                model.rowsChanged([row("new")] + rows)
                #expect(model.conversation == "b" && model.rows == ["b"], "a row arriving does not move it")
                model.rowsChanged([row("new"), row("a"), row("c"), row("d")])
                #expect(model.conversation == "c" && model.rows == ["c"], "the open one going selects the next")
                model.rowsChanged([row("c"), row("a")], scrolledAway: ["d"])
                model.rows = ["a"]
                model.rowsChanged([row("c")], scrolledAway: ["a"])
                #expect(model.conversation == "a" && model.rows == ["a"], "a chosen row scrolled away stays chosen")
                model.rowsChanged([row("c")])
                model.rows = ["c"]
                model.rowsChanged([])
                #expect(model.conversation == nil && model.rows.isEmpty)
                let many = MacMailSelection()
                many.rowsChanged([row("a", unread: true), row("b"), row("c"), row("d")])
                many.rows = ["b", "c"]
                many.rowsChanged([row("a", unread: true), row("d")])
                #expect(many.rows == ["d"])
                many.rows = ["a", "d"]
                let bulk = many.actions(drafts: [])
                #expect(many.conversation == nil && !bulk.canReply && !bulk.canForward)
                #expect(bulk.canDelete && bulk.canArchive && bulk.canMove && bulk.canFlag && bulk.canMarkRead)
                let mixed = MacMailSelection()
                mixed.rowsChanged([row("a"), row("x", account: "a2")])
                mixed.rows = ["a", "x"]
                #expect(!mixed.actions(drafts: []).canMove && mixed.actions(drafts: []).canDelete)
                let reply = MacMailSelection()
                reply.rowsChanged([row("a"), row("b", thread: "t9"), row("c")])
                reply.rows = ["b"]
                reply.rowsChanged([row("b2", thread: "t9"), row("a"), row("c")])
                #expect(reply.conversation == "b2", "a reply keeps its conversation selected")
            }
            try await step("the keys: arrows stop at the ends, Return opens one message in a window, Escape leaves the search, Delete deletes the choice") {
                let rows = ["a", "b", "c"]
                func state(_ chosen: Set<String>, searching: Bool = false) -> MacKeyState {
                    MacKeyState(rows: rows, selection: chosen, searching: searching)
                }
                #expect(MacKeyboard.handle(.next, in: state(["a"])) == .select("b"))
                #expect(MacKeyboard.handle(.previous, in: state(["b"])) == .select("a"))
                #expect(MacKeyboard.handle(.next, in: state(["c"])) == .none && MacKeyboard.handle(.previous, in: state(["a"])) == .none)
                #expect(MacKeyboard.handle(.next, in: state([])) == .select("a") && MacKeyboard.handle(.previous, in: state([])) == .select("c"))
                #expect(MacKeyboard.handle(.next, in: state(["a", "b"])) == .select("c"))
                #expect(MacKeyboard.handle(.previous, in: state(["b", "c"])) == .select("a"))
                #expect(MacKeyboard.handle(.open, in: state(["b"])) == .openWindow("b"))
                #expect(MacKeyboard.handle(.open, in: state(["a", "b"])) == .none && MacKeyboard.handle(.open, in: state([])) == .none)
                #expect(MacKeyboard.handle(.escape, in: state(["b"], searching: true)) == .leaveSearch)
                #expect(MacKeyboard.handle(.escape, in: state(["b"])) == .none && MacKeyboard.handle(.find, in: state(["b"])) == .focusSearch)
                #expect(MacKeyboard.handle(.delete, in: state(["a", "c"])) == .delete(["a", "c"]))
                #expect(MacKeyboard.handle(.delete, in: state([])) == .none)
                #expect(MacKeyboard.neighbour(.next, of: "b", in: rows) == "c" && MacKeyboard.neighbour(.previous, of: "b", in: rows) == "a")
                #expect(MacKeyboard.neighbour(.previous, of: "a", in: rows) == nil && MacKeyboard.neighbour(.next, of: "c", in: rows) == nil)
                #expect(MacKeyboard.neighbour(.next, of: "x", in: rows) == nil && MacKeyboard.neighbour(.next, of: "a", in: []) == nil)
                let windows = AppModel()
                windows.capabilities = .mac
                windows.openMessageWindow("b")
                let window = windows.messageWindows[0].id
                windows.mailListed = { rows }
                windows.showNeighbour(.next, inMessageWindow: window)
                windows.showNeighbour(.next, inMessageWindow: window)
                #expect(windows.messageWindow(window)?.message == "c")
                windows.showNeighbour(.previous, inMessageWindow: window)
                windows.showNeighbour(.previous, inMessageWindow: window)
                #expect(windows.messageWindow(window)?.message == "a")
            }
            try await step("menu commands answer the one row chosen, read, flag and archive go to the engine, and move opens the picker") {
                selection.rowsChanged(inbox.sections.flatMap(\.rows))
                let (read, unread) = (messages[0], messages[1])
                let one: Set = [read]
                commands.perform(.reply, on: one)
                commands.perform(.forward, on: one)
                #expect(app.composeWindows.map(\.kind) == [.reply(read), .forward(read)])
                commands.perform(.replyAll, on: Set(messages))
                #expect(app.composeWindows.count == 2)
                commands.perform(.markRead, on: [unread])
                commands.perform(.markUnread, on: [read])
                commands.perform(.flag, on: [read])
                await inbox.settled()
                #expect(await world.mail.message(unread)?.unread == false)
                #expect(await world.mail.message(read)?.unread == true)
                #expect(await world.mail.message(read)?.flagged == true)
                commands.perform(.move, on: [unread])
                #expect(commands.moving?.ids == [unread])
                commands.moving = nil
                selection.rows = [unread]
                let before = commands.target
                #expect(commands.target == before)
                selection.rows = [read]
                #expect(commands.target != before)
                #expect(commands.target.allows(.reply))
                commands.target(.reply)
                #expect(app.composeWindows.last?.kind == .reply(read) && commands.actions([read]).replyTarget == read)
                #expect(commands.target.allows(.blockSender))
            }
            try await step("flagging the chosen rows flags all, then none, and nothing goes through the undo window") {
                let (first, second) = (messages[0], messages[1])
                inbox.toggleFlag([first, second])
                await inbox.settled()
                #expect(await world.mail.message(first)?.flagged == true)
                #expect(await world.mail.message(second)?.flagged == true)
                inbox.toggleFlag([first, second])
                await inbox.settled()
                #expect(await world.mail.message(first)?.flagged == false)
                #expect(await world.mail.message(second)?.flagged == false)
                inbox.markRead([second], true)
                await inbox.settled()
                #expect(await world.mail.message(second)?.unread == false)
                #expect(inbox.pending.current == nil && !inbox.isSelecting)
            }
            try await step("Delete deletes with the undo window and Undo brings the conversation back, and Command Z follows the waiting batch") {
                let victim = messages[2]
                selection.rowsChanged(inbox.sections.flatMap(\.rows))
                selection.rows = [victim]
                commands.delete([victim])
                await inbox.settled()
                #expect(!inbox.shows(victim) && app.pendingMail.current != nil)
                app.pendingMail.undo()
                await inbox.settled()
                try await world.until { inbox.shows(victim) }
                #expect(await world.mail.message(victim)?.folder == world.mail.folder(account, .inbox))

                @MainActor func archived() async throws -> (world: MailWorld, pending: PendingMail, id: String, manager: UndoManager) {
                    var id = ""
                    let own = try await MailWorld.make { mail in
                        let anna = await mail.addAccount("anna@example.org")
                        id = await mail.add(anna)
                    }
                    let manager = UndoManager()
                    manager.groupsByEvent = false
                    own.app.pendingMail.stage([.archive([id])], hiding: [id], text: "Archived")
                    manager.beginUndoGrouping()
                    own.app.pendingMail.followUndo(on: manager)
                    manager.endUndoGrouping()
                    return (own, own.app.pendingMail, id, manager)
                }
                @MainActor func follow(_ pending: PendingMail, on manager: UndoManager) {
                    manager.beginUndoGrouping()
                    pending.followUndo(on: manager)
                    manager.endUndoGrouping()
                }
                let first = try await archived()
                defer { first.world.close() }
                #expect(first.manager.canUndo && first.manager.undoActionName == "Archived")
                first.manager.undo()
                #expect(first.pending.current == nil && !first.pending.hidden.contains(first.id))
                #expect(first.manager.canRedo && first.manager.redoActionName == "Archived")
                first.manager.redo()
                #expect(first.pending.current?.changes == [.archive([first.id])] && first.pending.hidden.contains(first.id))
                first.manager.undo()
                first.manager.redo()
                first.manager.undo()
                #expect(first.pending.current == nil && first.manager.canRedo)
                first.pending.followUndo(on: first.manager)
                #expect(first.manager.canRedo, "the manager keeps its redo when the batch goes")

                let second = try await archived()
                defer { second.world.close() }
                let window = UndoManager()
                window.groupsByEvent = false
                follow(second.pending, on: window)
                window.undo()
                #expect(second.pending.current == nil && !second.pending.hidden.contains(second.id))
                second.pending.followUndo(on: second.manager)
                second.pending.followUndo(on: window)
                #expect(!second.manager.canUndo && !second.manager.canRedo && window.canRedo)

                let third = try await archived()
                defer { third.world.close() }
                third.manager.undo()
                var putAside: [Set<String>] = []
                third.pending.stage(
                    [.archive([third.id])], hiding: [third.id], text: "Not phishing", restore: { _ in },
                    putAside: { putAside.append($0) })
                follow(third.pending, on: third.manager)
                third.manager.undo()
                third.manager.redo()
                #expect(putAside == [[third.id], [third.id]])

                let fourth = try await archived()
                defer { fourth.world.close() }
                fourth.manager.undo()
                fourth.pending.stage([.delete([fourth.id])], hiding: [fourth.id], text: "Deleted")
                follow(fourth.pending, on: fourth.manager)
                fourth.pending.undo()
                fourth.pending.followUndo(on: fourth.manager)
                #expect(!fourth.manager.canUndo)
                fourth.pending.stage([.delete([fourth.id])], hiding: [fourth.id], text: "Deleted")
                #expect(!fourth.pending.canRedo)
                fourth.pending.redo()
                #expect(fourth.pending.current?.changes == [.delete([fourth.id])])

                let fifth = try await archived()
                defer { fifth.world.close() }
                fifth.manager.undo()
                fifth.pending.stage([.archive([fifth.id])], hiding: [fifth.id], text: "Archived")
                follow(fifth.pending, on: fifth.manager)
                await fifth.pending.commitNow().value
                fifth.pending.followUndo(on: fifth.manager)
                #expect(!fifth.manager.canUndo)
                #expect(await fifth.world.mail.message(fifth.id)?.folder == fifth.world.mail.folder(fifth.world.app.engineAccounts[0].id, .archive))
            }
            try await step("reporting junk, phishing and not junk, blocking a sender, and a delete in Trash that asks first") {
                selection.rowsChanged(inbox.sections.flatMap(\.rows))
                let (target, other, blocked) = (messages[3], messages[4], messages[5])
                #expect(commands.actions([target]).canReport && !commands.actions([target]).canNotJunk)
                commands.perform(.reportPhishing, on: [target])
                commands.perform(.reportJunk, on: [other])
                await inbox.settled()
                await inbox.pending.commit()
                let reports = await world.commands("mail.report").map(\.params)
                #expect(reports.contains(["ids": target, "phishing": "yes"]) && reports.contains(["ids": other]))

                var inJunk: [String] = []
                let junkWorld = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
                    let anna = await mail.addAccount("anna@example.org")
                    inJunk = [await mail.add(anna, .junk, unread: false), await mail.add(anna, .junk)]
                }
                defer { junkWorld.close() }
                let junkInbox = InboxModel(app: junkWorld.app, scope: .folder(await junkWorld.mail.folder(junkWorld.app.engineAccounts[0].id, .junk)), defaults: freshDefaults())
                await junkInbox.settled()
                let junkSelection = MacMailSelection()
                junkSelection.rowsChanged(junkInbox.sections.flatMap(\.rows))
                let junkCommands = MacMailCommands(app: junkWorld.app, inbox: junkInbox, selection: junkSelection)
                #expect(!junkCommands.actions([inJunk[0]]).canReport && junkCommands.actions([inJunk[0]]).canNotJunk)
                junkSelection.rows = [inJunk[0]]
                #expect(junkCommands.target.allows(.notJunk) && !junkCommands.target.allows(.reportJunk) && !junkCommands.target.allows(.blockSender))
                junkCommands.perform(.notJunk, on: [inJunk[0]])
                await junkInbox.settled()
                await junkInbox.pending.commit()
                #expect(await junkWorld.commands("mail.report").last?.params == ["ids": inJunk[0], "notJunk": "yes"])

                selection.rowsChanged(inbox.sections.flatMap(\.rows))
                selection.rows = [blocked]
                commands.target(.blockSender)
                await inbox.settled()
                #expect(!inbox.shows(blocked))
                #expect(await world.commands("mail.block").isEmpty)
                await inbox.pending.commit()
                #expect(await world.commands("mail.block").last?.params == ["ids": blocked])

                var trash: [String] = []
                let trashed = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
                    let anna = await mail.addAccount("anna@example.org")
                    trash = [await mail.add(anna, .trash), await mail.add(anna, .trash)]
                }
                defer { trashed.close() }
                let trashInbox = InboxModel(app: trashed.app, scope: .folder(await trashed.mail.folder(trashed.app.engineAccounts[0].id, .trash)), defaults: freshDefaults())
                await trashInbox.settled()
                let trashSelection = MacMailSelection()
                trashSelection.rowsChanged(trashInbox.sections.flatMap(\.rows))
                let trashCommands = MacMailCommands(app: trashed.app, inbox: trashInbox, selection: trashSelection)
                trashCommands.perform(.delete, on: [])
                #expect(trashCommands.deletingForGood == nil)
                trashCommands.perform(.delete, on: [trash[0]])
                #expect(trashCommands.deletingForGood?.ids == [trash[0]])
                await trashInbox.settled()
                #expect(trashInbox.shows(trash[0]))
            }
            try await step("opening a message is a window of its own, a draft is written on, and several chosen open nothing") {
                commands.open(Set(messages))
                #expect(app.messageWindows.isEmpty)
                commands.open([messages[0]])
                #expect(app.messageWindows.map(\.message) == [messages[0]])
                var drafts: [String] = []
                let writing = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
                    let anna = await mail.addAccount("anna@example.org")
                    drafts = [await mail.add(anna, .drafts)]
                }
                defer { writing.close() }
                let draftInbox = InboxModel(app: writing.app, scope: .folder(await writing.mail.folder(writing.app.engineAccounts[0].id, .drafts)), defaults: freshDefaults())
                await draftInbox.settled()
                let draftSelection = MacMailSelection()
                draftSelection.rowsChanged(draftInbox.sections.flatMap(\.rows))
                let draftCommands = MacMailCommands(app: writing.app, inbox: draftInbox, selection: draftSelection)
                draftCommands.open([drafts[0]])
                #expect(writing.app.composeWindows.map(\.kind) == [.draft(drafts[0])] && writing.app.messageWindows.isEmpty)
                let actions = MailActions(selection: MailSelection(rows: []))
                let one = MailCommandTarget(actions: actions, subject: "t1") { _ in }
                #expect(MailCommandTarget(actions: actions, subject: "t1") { _ in } == one)
                #expect(MailCommandTarget(actions: actions, subject: "t2") { _ in } != one)
            }
            try await step("dropping rows on a folder moves them all with one Undo, a drop on a folder that refuses or the same folder does nothing") {
                selection.rowsChanged(inbox.sections.flatMap(\.rows))
                let listed = [messages[6], messages[7]]
                selection.rows = Set(listed)
                let drag = try #require(commands.drag([listed[0]]))
                #expect(Set(drag.ids) == Set(listed))
                let target = try #require(app.engineFolders.first { $0.id == receipts })
                #expect(commands.drop(drag, onto: target))
                await inbox.settled()
                #expect(!inbox.shows(listed[0]) && !inbox.shows(listed[1]))
                #expect(app.pendingMail.current?.hidden.isSuperset(of: Set(listed)) == true)
                app.pendingMail.undo()
                try await world.until { inbox.shows(listed[0]) && inbox.shows(listed[1]) }
                func folder(_ id: String, account: String = "a1", kind: MailFolderKind = .other) -> MailFolder {
                    MailFolder(id: id, account: account, name: id, kind: kind)
                }
                let single = MessageDrag(account: "a1", ids: ["m1", "m2"], folders: ["inbox", "inbox"])
                #expect(MacDrop.decide(single, onto: folder("inbox", kind: .inbox)) == .refuse)
                let mixed = MessageDrag(account: "a1", ids: ["m1", "m2"], folders: ["inbox", "work"])
                #expect(MacDrop.decide(mixed, onto: folder("work")) == .move(["m1"], to: "work"))
                let lone = MessageDrag(account: "a1", ids: ["m1"], folders: ["inbox"])
                #expect(MacDrop.decide(lone, onto: folder("work", account: "a2")) == .refuse)
                #expect(MacDrop.decide(lone, onto: folder("junk", kind: .junk)) == .move(["m1"], to: "junk"))
                #expect(MacDrop.decide(MessageDrag(account: "a1", ids: ["m1", "m2"], folders: ["inbox"]), onto: folder("work")) == .refuse)
                #expect(MacDrop.decide(MessageDrag(account: "a1", ids: [], folders: []), onto: folder("work")) == .refuse)
                let encoded = try JSONEncoder().encode(lone)
                let fields = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
                #expect(Set(fields.keys) == ["account", "ids", "folders"])
                #expect(try JSONDecoder().decode(MessageDrag.self, from: encoded) == lone)
            }
            try await step("dropped files are sorted and capped by the attachment rules, a link is no failed file, and addresses drop as recipients") {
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
                let sorted = MacDrop.files([file, empty, directory, link, base.appendingPathComponent("gone.txt")])
                #expect(sorted.accepted == [file] && sorted.refused == 4)
                let huge = base.appendingPathComponent("huge.bin")
                FileManager.default.createFile(atPath: huge.path, contents: nil)
                let handle = try FileHandle(forWritingTo: huge)
                try handle.truncate(atOffset: 40 << 20)
                try handle.close()
                let rig = try await ComposeRig.make()
                let model = try await rig.model()
                let failures = await MacDrop.attach([huge, file], to: model)
                #expect(failures.tooLarge == 1 && model.attachments.map(\.name) == ["note.txt"])
                let web = try #require(URL(string: "https://example.org/page"))
                #expect(!ComposeModel.holdsFiles([web]) && ComposeModel.holdsFiles([web, file]))
                let alone = await MacDrop.attach([web], to: model)
                #expect(alone.unreadable == 0 && alone.isEmpty)
                for name in ["Bo Ek", "Ek, Bo", "Bo \"the boss\" Ek", "Bo <boss@example.org>", "Bo\nEk", "Bo; Ek", "", nil] as [String?] {
                    let address = MailAddress(name: name, email: "bo@example.org")
                    let dropped = RecipientParser.dropped([DraggableAddress.text(address)], as: MailAddress.self)
                    #expect(dropped.map(\.email) == ["bo@example.org"], "\(String(describing: name))")
                    #expect(dropped.first?.name == nil || dropped.first?.name == name)
                }
                let several = RecipientParser.dropped(["Bo Ek <bo@example.org>", "cy@example.org; dana@example.org"], as: MailAddress.self)
                #expect(several.map(\.email) == ["bo@example.org", "cy@example.org", "dana@example.org"])
                #expect(RecipientParser.dropped(["see you at lunch"], as: MailAddress.self).isEmpty)
                #expect(RecipientParser.dropped([], as: MailAddress.self).isEmpty)
            }
            try await step("copied messages and contacts are one clean line each") {
                let text = MacListCopy.text([
                    MailRow(id: "a", thread: "t-a", account: "a1", folder: "inbox", date: Date(timeIntervalSince1970: 1_800_000_000),
                        from: MailAddress(name: "Maja Ek", email: "maja.ek@example.org"), subject: "Lunch", preview: "Secret body"),
                    MailRow(id: "b", thread: "t-b", account: "a1", folder: "inbox", date: Date(timeIntervalSince1970: 1_800_000_000),
                        from: MailAddress(email: "bo@example.org"), subject: "Report"),
                ])
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                #expect(lines.count == 2 && lines[0].split(separator: "\t").first == "Maja Ek <maja.ek@example.org>")
                #expect(lines[1].split(separator: "\t").first == "bo@example.org" && !text.contains("Secret body"))
                let broken = MacListCopy.text([
                    MailRow(id: "a", thread: "t-a", account: "a1", folder: "inbox", date: Date(timeIntervalSince1970: 1_800_000_000),
                        from: MailAddress(name: "Maja\tEk", email: "maja@example.org"), subject: "Two\r\nlines")
                ])
                #expect(!broken.contains("\n") && !broken.contains("\r") && broken.split(separator: "\t").count == 3)
                #expect(MacListCopy.text([
                    ContactRow(id: "c1", account: "a1", book: "b1",
                        details: ContactFields(displayName: "Maja Ek", emails: [ContactEntry(value: "maja.ek@example.org")])),
                    ContactRow(id: "c2", account: "a1", book: "b1", details: ContactFields(displayName: "Bo Lind")),
                ]) == "Maja Ek <maja.ek@example.org>\nBo Lind")
                #expect(MacListCopy.text([MailRow]()).isEmpty && MacListCopy.text([ContactRow]()).isEmpty)
            }
            try await step("the toolbar enables what the actions allow, and the calendar and contacts have no mail items") {
                let answers: Set<MacToolbarItem> = [.reply, .replyAll, .forward]
                let changes: Set<MacToolbarItem> = [.delete, .archive, .move, .flag, .markRead]
                let always: Set<MacToolbarItem> = [.newMessage, .sync]
                let cases: [(String, MailSelection, Set<MacToolbarItem>)] = [
                    ("nothing", .none, always),
                    ("a message", MailSelection(conversation: [row("m1")]), always.union(answers).union(changes)),
                    ("a draft", MailSelection(conversation: [row("m2", folder: "drafts")], draftFolders: ["drafts"]), always.union(changes)),
                    ("several", MailSelection(rows: [row("m3"), row("m4")]), always.union(changes)),
                    ("two accounts", MailSelection(rows: [row("m5"), row("m6", account: "a2")]), always.union(changes).subtracting([.move])),
                ]
                for (name, chosen, enabled) in cases {
                    let toolbar = MacToolbarItems(section: .mail, actions: MailActions(selection: chosen))
                    #expect(Set(toolbar.items.filter(toolbar.isEnabled)) == enabled, "\(name)")
                }
                let none = MacToolbarItems(section: .mail, actions: nil)
                #expect(Set(none.items.filter(none.isEnabled)) == always)
                let mail: Set<MacToolbarItem> = [.newMessage, .reply, .replyAll, .forward, .delete, .archive, .move, .flag, .markRead, .sync]
                let calendar = MacToolbarItems(section: .calendar, actions: MailActions(selection: .none))
                #expect(Set(calendar.items).isDisjoint(with: mail) && calendar.items.allSatisfy(calendar.isEnabled))
                #expect(Set(MacToolbarItems(section: .contacts, actions: nil).items).isDisjoint(with: mail))
            }
            try await step("the search field clears with the section, shows the folder for an empty query, follows the search closed elsewhere and a person chosen") {
                let search = MacSearch(app: app, contacts: ContactsModel(app: app))
                search.text = "lunch"
                #expect(app.isSearching && app.search?.query == "lunch" && search.showsResults)
                search.sectionChanged(to: .contacts)
                #expect(search.text.isEmpty && !app.isSearching)
                search.sectionChanged(to: .mail)
                search.text = "   "
                #expect(!app.isSearching && !search.showsResults)
                search.text = "lunch"
                search.text = ""
                #expect(!app.isSearching && app.search == nil && !search.showsResults)
                let inboxFolder = try #require(app.engineFolders.first { $0.kind == .inbox })
                let closings: [(String, () -> Void)] = [
                    ("folder", { app.open(inboxFolder.id) }),
                    ("message", { app.messageToOpen = "m-elsewhere" }),
                    ("account", { app.showAccount(nil) }),
                ]
                for (name, close) in closings {
                    search.text = "lunch"
                    #expect(search.showsResults, "\(name)")
                    close()
                    #expect(!app.isSearching && !search.showsResults, "\(name)")
                    try await world.until { search.text.isEmpty }
                    app.messageToOpen = nil
                }
                search.text = "anna"
                let model = try #require(app.search)
                let person = SearchPerson(name: "Anna", emails: ["anna@example.org"], detail: "", contact: nil)
                #expect(model.choose(person))
                model.query = ""
                try await world.until { search.text.isEmpty }
                #expect(search.showsResults && app.isSearching)
                search.text = "lunch"
                #expect(model.query == "lunch" && model.token == person)
                search.text = ""
                #expect(search.showsResults)
                model.removeToken()
                try await world.until { !app.isSearching }
                #expect(!search.showsResults)
                search.leave()
                #expect(search.offersKinds)
            }
        }

        @Test(.scenario) func theSidebarAndTheColumns() async throws {
            var made: (account: String, receipts: String, projects: String, plans: String) = ("", "", "", "")
            let world = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
                let anna = await mail.addAccount("anna@example.org")
                let receipts = await mail.addFolder(anna, "Receipts")
                let projects = await mail.addFolder(anna, "Projects")
                let plans = await mail.addFolder(anna, "Plans", parent: projects)
                await mail.addFolder(anna, "Drafts 2", parent: plans)
                made = (anna, receipts, projects, plans)
            }
            defer { world.close() }
            let (account, receipts, projects, plans) = made
            let app = world.app
            let drawer = DrawerModel(app: app, selected: nil, pending: app.pendingMail)
            let navigation = MacNavigation(app: app, drawer: drawer, calendar: CalendarModel(app: app), contacts: ContactsModel(app: app))
            let inbox = await world.mail.folder(account, .inbox)
            func inboxRow() -> MailFolder? { navigation.mailGroups.first?.folders.first { $0.folder.kind == .inbox }?.folder }

            try await step("a clicked row is what the mail shows, a section keeps its own selection, and subfolders stand under their parent") {
                await drawer.setFavorites([receipts])
                try await waitUntil("the favourite") { navigation.favorites.map(\.id) == [receipts] }
                navigation.sidebarSelection = .favorite(receipts)
                #expect(app.scope == .folder(receipts) && navigation.sidebarSelection == .favorite(receipts))
                navigation.sidebarSelection = .folder(receipts)
                #expect(navigation.sidebarSelection == .folder(receipts))
                navigation.sidebarSelection = .allInboxes
                #expect(app.scope == .allAccounts && navigation.sidebarSelection == .allInboxes)
                navigation.sidebarSelection = .folder(inbox)
                navigation.sidebarSelection = nil
                #expect(app.scope == .folder(inbox))
                navigation.select(folder: receipts)
                navigation.select(section: .contacts)
                navigation.bookSelection = "book-1"
                navigation.select(section: .calendar)
                #expect(navigation.section == .calendar && navigation.folder == receipts)
                navigation.select(section: .mail)
                #expect(navigation.folder == receipts && navigation.sidebarSelection == .folder(receipts))
                navigation.select(section: .contacts)
                #expect(navigation.bookSelection == "book-1")
                navigation.select(section: .mail)
                let tree = try #require(navigation.mailGroups.first?.folders)
                let top = try #require(tree.first { $0.id == projects })
                #expect(top.children?.map(\.id) == [plans] && top.children?.first?.children?.map(\.folder.name) == ["Drafts 2"])
                #expect(tree.first { $0.folder.kind == .inbox }?.children == nil && !tree.contains { $0.id == plans })
            }
            try await step("the window title names the folder and its unread count, and the sidebar follows the counts, a staged move and undo") {
                await world.broadcast(MailBroadcast(account: account, folder: inbox, added: ["m1"], threads: ["t1"], unread: 3))
                try await waitUntil("the count") { navigation.inboxesUnread == 3 }
                navigation.select(folder: inbox)
                #expect(navigation.title == MacWindowTitle(name: L10n.string("Inbox"), unread: 3))
                #expect(inboxRow().map(navigation.unread) == 3)
                app.pendingMail.stage([.archive(["m1"])], hiding: ["m1"], text: "Archived", unread: [inbox: 1])
                #expect(navigation.inboxesUnread == 2 && inboxRow().map(navigation.unread) == 2)
                app.pendingMail.undo()
                #expect(navigation.inboxesUnread == 3 && inboxRow().map(navigation.unread) == 3)
                navigation.select(folder: receipts)
                await world.broadcast(MailBroadcast(account: account, folder: receipts, added: ["m2"], threads: ["t2"], unread: 2))
                try await waitUntil("the folder's count") { navigation.title.unread == 2 }
                #expect(navigation.title == MacWindowTitle(name: "Receipts", unread: 2))
                navigation.select(section: .calendar)
                #expect(navigation.title.unread == 0 && navigation.title.name != "Receipts")
                navigation.select(section: .mail)
            }
            try await step("the sidebar follows a folder made or removed on the server, a favourite, and the account chosen in the drawer") {
                await world.mail.addFolder(account, "Newcomers")
                await world.broadcastFolders(account)
                try await waitUntil("the new folder") { navigation.mailGroups.first?.folders.contains { $0.folder.name == "Newcomers" } == true }
                navigation.select(folder: receipts)
                await world.mail.removeFolder(receipts)
                await world.broadcastFolders(account)
                try await waitUntil("the fallback") { navigation.folder != receipts }
                #expect(navigation.folder == inbox && navigation.sidebarSelection == .folder(inbox))
                let projectsRow = { navigation.mailGroups.first?.folders.first { $0.id == projects }?.folder }
                #expect(projectsRow()?.favorite == false)
                await drawer.setFavorites([projects])
                #expect(projectsRow()?.favorite == true && navigation.favorites.map(\.id) == [projects])
                await drawer.setFavorites([])
                let bo = await world.mail.addAccount("bo@example.org")
                await app.reloadEngineAccounts()
                await app.reloadEngineFolders()
                app.engineAnsweredAgain()
                #expect(navigation.mailGroups.map(\.account.id) == [account, bo])
                let boInbox = await world.mail.folder(bo, .inbox)
                await world.broadcast(MailBroadcast(account: bo, folder: boInbox, added: ["m5"], threads: ["t5"], unread: 2))
                let annas = navigation.inboxesUnread
                try await waitUntil("bo's count") { navigation.inboxesUnread == annas + 2 }
                drawer.selected = account
                #expect(navigation.mailGroups.filter { !$0.folders.isEmpty }.map(\.account.id) == [account])
                #expect(navigation.inboxesUnread == annas)
                drawer.selected = nil
                #expect(navigation.inboxesUnread == annas + 2)
                await world.mail.removeAccount(bo)
                await app.reloadEngineAccounts()
                await app.reloadEngineFolders()
                app.engineAnsweredAgain()
                #expect(navigation.mailGroups.map(\.account.id) == [account])
            }
            try await step("a reload redraws what reads the sidebar's folders, and a count change redraws only that count") {
                _ = navigation.mailGroups
                let changed = Mutex(false)
                withObservationTracking {
                    _ = navigation.mailGroups
                    _ = navigation.inboxesUnread
                } onChange: { changed.withLock { $0 = true } }
                await world.mail.addFolder(account, "Later")
                await app.reloadEngineFolders()
                drawer.reload()
                #expect(changed.withLock { $0 })
                let inboxFolder = try #require(inboxRow())
                let tree = Mutex(false)
                withObservationTracking {
                    _ = navigation.mailGroups
                    _ = navigation.favorites
                    _ = navigation.hasInbox
                    _ = navigation.sidebarSelection
                } onChange: { tree.withLock { $0 = true } }
                let count = Mutex(false)
                withObservationTracking { _ = navigation.unread(inboxFolder) } onChange: { count.withLock { $0 = true } }
                await world.broadcast(MailBroadcast(account: account, folder: inbox, added: ["m6"], threads: ["t6"], unread: 9))
                try await waitUntil("the count") { navigation.unread(inboxFolder) == 9 }
                #expect(count.withLock { $0 } && !tree.withLock { $0 })
                let empty = try await MailWorld.make { mail in
                    let other = await mail.addAccount("empty@example.org")
                    await mail.removeFolders(of: other)
                }
                defer { empty.close() }
                let bare = MacNavigation(app: empty.app, drawer: DrawerModel(app: empty.app, selected: nil))
                #expect(bare.sidebarSelection == nil && bare.mailGroups.first?.folders.isEmpty == true)
                bare.select(folder: "f-none")
                #expect(bare.sidebarSelection == nil)
            }
            try await step("pane widths follow the drag, never past their ends, and a saved width out of bounds is brought back") {
                let today = MacPaneBounds.today
                #expect(today.dragged(from: 260, by: -40) == .width(300) && today.dragged(from: 260, by: 30) == .width(230))
                #expect(today.dragged(from: 300, by: -500) == .width(today.widest))
                #expect(today.dragged(from: 260, by: 260 - (today.narrowest - 10)) == .width(today.narrowest))
                #expect(today.dragged(from: 260, by: 200) == .close)
                let event = MacPaneBounds.event
                #expect(event.dragged(from: event.standard, by: 1_000) == .width(event.narrowest))
                #expect(today.shown(10) == today.narrowest && today.shown(.infinity) == today.widest && today.shown(.nan) == today.standard)
            }
            try await step("the calendar view choices change the range, an event selected shows its details in the pane, and a calendar hidden stays hidden through a sync") {
                let fixture = try await CalendarFixture.make()
                defer { fixture.world.close() }
                let model = await fixture.model()
                MacCalendarViews.prepare(model)
                model.anchorDay = fixture.at(day: 11, 12)
                var shown: [CalendarMode: Int] = [:]
                for mode in MacCalendarViews.modes {
                    model.mode = mode
                    await model.settled()
                    shown[mode] = model.days.count
                }
                #expect(shown[.day] == 1 && shown[.workWeek] == 5 && shown[.week] == 7)
                #expect((shown[.month] ?? 0) >= 28 && (shown[.month] ?? 0) % 7 == 0 && !model.isLandscape)
                let calendarApp = fixture.app
                let calendarNavigation = MacNavigation(app: calendarApp, drawer: DrawerModel(app: calendarApp, selected: nil), calendar: model)
                let request = EventRequest(event: try await fixture.timed("Dentist", day: 12, 9), occurrence: nil)
                calendarNavigation.select(section: .calendar)
                calendarApp.eventToShow = request
                #expect(calendarNavigation.eventInPane == request && calendarNavigation.eventSheet == nil && calendarApp.eventEditor == nil)
                var closed = 0
                EventDetailsView(app: calendarApp, request: request) {
                    closed += 1
                    calendarApp.eventToShow = nil
                }.close()
                #expect(closed == 1 && calendarNavigation.eventInPane == nil && calendarNavigation.eventSheet == nil)
                calendarNavigation.select(section: .mail)
                calendarApp.showEvent(request)
                #expect(calendarNavigation.section == .calendar && calendarNavigation.eventInPane == request)
                calendarApp.selectedTab = .mail
                #expect(calendarNavigation.eventInPane == nil && calendarNavigation.eventSheet == request)
                let work = try await fixture.calendar("Work")
                let home = try await fixture.calendar("Home")
                calendarNavigation.toggle(calendar: work)
                await fixture.world.engine.broadcast("calendar", .object(["account": .string(fixture.anna)]))
                await calendarApp.pullCalendars()
                model.reload()
                await model.settled()
                #expect(!calendarNavigation.calendarSelection.contains(work) && calendarNavigation.calendarSelection.contains(home))
            }
            try await step("deleting the open contact selects the next one") {
                let contacts = try await ContactsWorld.make()
                defer { contacts.world.close() }
                let bo = await contacts.add("Bo", in: contacts.books[0])
                let cy = await contacts.add("Cy", in: contacts.books[0])
                let dan = await contacts.add("Dan", in: contacts.books[0])
                let model = ContactsModel(app: contacts.app)
                model.reload()
                await model.settled()
                model.selected = cy
                await contacts.mail.changeContacts { $0.remove(cy) }
                model.reload()
                await model.settled()
                #expect(model.selected == dan)
                await contacts.mail.changeContacts { $0.remove(dan) }
                model.reload()
                await model.settled()
                #expect(model.selected == bo)
            }
        }

        @Test(.scenario) func windowsMenusAndSettingsOnTheMac() async throws {
            try await step("every compose is a window of its own, a closed window is gone, and each is handed out to open once") {
                let app = AppModel()
                app.capabilities = .mac
                app.compose(.new)
                app.compose(.reply("m4"))
                #expect(app.composeWindows.map(\.kind) == [.new, .reply("m4")] && app.composeRequest == nil && app.pendingCompose == nil)
                let second = app.composeWindows[1]
                #expect(app.composeWindow(second.id) == second)
                app.openMessageWindow("m7")
                let compose = app.composeWindows[0].id
                let message = app.messageWindows[0].id
                #expect(app.messageWindow(message)?.message == "m7")
                app.windowClosed(compose)
                app.windowClosed(message)
                #expect(app.composeWindow(compose) == nil && app.messageWindow(message) == nil)
                let fresh = AppModel()
                fresh.capabilities = .mac
                fresh.compose(.new)
                fresh.openMessageWindow("m7")
                let (newCompose, newMessage) = (fresh.composeWindows[0].id, fresh.messageWindows[0].id)
                #expect(fresh.windowsToOpen() == [.compose(newCompose), .message(newMessage)] && fresh.windowsToOpen().isEmpty)
                fresh.compose(.reply("m4"))
                #expect(fresh.windowsToOpen() == [.compose(fresh.composeWindows[1].id)])
                let closed = AppModel()
                closed.capabilities = .mac
                closed.compose(.new)
                closed.windowClosed(closed.composeWindows[0].id)
                #expect(closed.windowsToOpen().isEmpty)
                let phone = AppModel()
                phone.compose(.new)
                phone.compose(.reply("m4"))
                phone.openMessageWindow("m7")
                #expect(phone.composeWindows.isEmpty && phone.messageWindows.isEmpty)
                #expect(phone.composeRequest?.kind == .new && phone.pendingCompose?.kind == .reply("m4"))
                let notice = AppModel()
                notice.capabilities = .mac
                notice.showMessage(MessageRequest(message: "m9", account: "a1"))
                #expect(notice.messageWindows.map(\.message) == ["m9"] && notice.messageToOpen == nil)
                notice.showMessage(MessageRequest(message: nil, account: "a1"))
                #expect(notice.messageWindows.count == 1 && notice.selectedTab == .mail)
                #expect(MessageLeading.of(inPane: false) == .back && MessageLeading.of(inPane: true) == .widen)
            }
            try await step("the compose menu sends and saves only while it can, and print follows the conversation in front") {
                var sent = 0
                MacComposeCommands(canSend: false, canSave: true, save: {}, send: { sent += 1 }).sendMessage()
                MacComposeCommands(canSend: true, canSave: true, save: {}, send: { sent += 1 }).sendMessage()
                #expect(sent == 1)
                var saved = 0
                MacComposeCommands(canSend: false, canSave: false, save: { saved += 1 }, send: {}).saveDraft()
                MacComposeCommands(canSend: false, canSave: true, save: { saved += 1 }, send: {}).saveDraft()
                #expect(saved == 1)
                let first = NSObject()
                #expect(MacPrint(owner: first) {} == MacPrint(owner: first) {} && MacPrint(owner: first) {} != MacPrint(owner: NSObject()) {})
                let off = MacComposeCommands(canSend: false, canSave: true, save: {}, send: {})
                #expect(off == MacComposeCommands(canSend: false, canSave: true, save: {}, send: {}))
                #expect(off != MacComposeCommands(canSend: true, canSave: true, save: {}, send: {}))
                #expect(off != MacComposeCommands(canSend: false, canSave: false, save: {}, send: {}))
            }
            try await step("Command Backspace deletes text while typing and mail on the list, a page's field keeps it, and a click deletes mail") {
                @MainActor func window() -> NSWindow {
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    return window
                }
                @MainActor func backspace(_ window: NSWindow) -> NSEvent? {
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)
                }
                let typing = window()
                let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
                typing.contentView = text
                text.string = "lunch on friday"
                text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
                let key = try #require(backspace(typing))
                #expect(MacMenuKeys.keyBelongsToText(key, responder: text) && text.string.isEmpty)
                let listing = window()
                let list = NSTableView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
                listing.contentView = list
                let listKey = try #require(backspace(listing))
                #expect(!MacMenuKeys.keyBelongsToText(listKey, responder: list) && !MacMenuKeys.keyBelongsToText(listKey, responder: nil))
                text.string = "lunch"
                let click = try #require(NSEvent.mouseEvent(
                    with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: typing.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
                #expect(!MacMenuKeys.keyBelongsToText(click, responder: text) && text.string == "lunch")
                let field = FakePage(typing: true)
                var deleted = false
                MacMenuKeys.route(key, responder: field) { deleted = true }
                #expect(!deleted && field.typed == [key])
                let plain = FakePage(typing: false)
                MacMenuKeys.route(key, responder: plain) { deleted = true }
                #expect(deleted && plain.typed.isEmpty)
                deleted = false
                MacMenuKeys.route(click, responder: field) { deleted = true }
                #expect(deleted)
            }
            try await step("quitting commits a pending move, asks the engine nothing when there is none, and closes every sheet the model presents") {
                var made = ("", "")
                let world = try await MailWorld.make(prepare: { $0.capabilities = .mac }) { mail in
                    let account = await mail.addAccount("anna@example.org")
                    made = (account, await mail.add(account))
                }
                defer { world.close() }
                let asked = await world.engine.commands.count
                await world.app.prepareToQuit()
                #expect(await world.engine.commands.count == asked && world.app.engineStatus == .ready)
                world.app.pendingMail.stage([.archive([made.1])], hiding: [made.1], text: "Archived")
                await world.app.prepareToQuit()
                #expect(world.app.pendingMail.current == nil)
                #expect(await world.mail.message(made.1)?.folder == world.mail.folder(made.0, .archive))

                let app = AppModel()
                app.capabilities = .mac
                app.isAddingAccount = true
                app.isShowingSettings = true
                app.isShowingHelp = true
                app.personToShow = PersonRequest(address: MailAddress(email: "bo@example.org"))
                app.eventToShow = EventRequest(event: "e1", occurrence: nil)
                app.showNewContact()
                app.showNewEvent()
                app.setup.isBringingSetup = true
                app.signInFailure = SignInFailure(text: "Not signed in", isSwitch: false)
                app.localSheet(UUID(), isOpen: true)
                let closes = app.localSheetCloses
                app.pendingPerson = PersonRequest(address: MailAddress(email: "cy@example.org"))
                app.pendingEvent = EventRequest(event: "e2", occurrence: nil)
                var shown: String? = "Allow mail.example.org?"
                let watching = QuitSheets.closing.sink { _ in shown = nil }
                app.closeSheetsForQuit()
                watching.cancel()
                #expect(!app.isPresenting && app.eventToShow == nil && app.signInFailure == nil && app.localSheetCloses != closes)
                #expect(shown == nil)
                app.openPending()
                #expect(app.personToShow == nil && app.eventToShow == nil)
                var stayed = true
                let silent = QuitSheets.closing.sink { _ in stayed = false }
                let calm = AppModel()
                calm.compose(.new)
                calm.openPending()
                silent.cancel()
                #expect(stayed)
            }
            try await step("a quit request is answered once with its own decision, an overtaken or abandoned one is told, and a refused terminate asks again") {
                var requests = QuitRequests()
                let request = requests.begin()
                #expect(!requests.isReady)
                #expect(requests.answer(request)?.quits == true && requests.isReady && requests.answer(request) == nil)
                requests.terminateRefused()
                #expect(!requests.isReady)
                let first = requests.begin()
                let second = requests.begin()
                #expect(requests.answer(first) == nil && requests.answer(second) != nil && requests.answer(second) == nil)
                var events = QuitRequests()
                let event = events.begin(event: 7)
                #expect(events.unansweredEvents == [7])
                #expect(events.answer(event) == QuitAnswer(quits: true, events: [7]) && events.unansweredEvents.isEmpty)
                let abandoned = events.begin(event: 8)
                #expect(events.answer(abandoned, staying: true) == QuitAnswer(quits: false, events: [8]) && !events.isReady)
                let joined = events.begin(event: 1)
                events.join(event: 2)
                #expect(events.answer(joined, staying: true) == QuitAnswer(quits: false, events: [1, 2]))
                events.join(event: 3)
                let next = events.begin()
                #expect(events.answer(next) == QuitAnswer(quits: true, events: [3]))
                let overtaken = events.begin(event: 1)
                let later = events.begin(event: 2)
                #expect(events.answer(overtaken) == nil && events.answer(later) == QuitAnswer(quits: true, events: [1, 2]))
            }
            try await step("the Mac reaches its daemon again and says it is the Mac, gives up after its attempts, stops when quitting, and a phone does not try") {
                func daemon() -> ScriptedEngine {
                    ScriptedEngine { request, _ in
                        switch request.command {
                        case "accounts.list":
                            let account = JSONValue.object([
                                "id": .string("6f1c2e4a-8b3d-4c5e-9f20-1a2b3c4d5e6f"), "name": .string("Work"),
                                "address": .string("work@example.org"), "provider": .string("standard"),
                                "sync": .object(["state": .string("synced"), "pending": .number(0)])
                            ])
                            return [ScriptedEngine.result(.object(["accounts": .array([account])]))]
                        case "sync.refresh": return [ScriptedEngine.result(.object(["accounts": .array([])]))]
                        default: return [ScriptedEngine.result(.object([:]))]
                        }
                    }
                }
                @MainActor func mac(_ engine: ScriptedEngine, host: FakeEngineHost = FakeEngineHost()) -> AppModel {
                    let app = AppModel(client: AppModel.engineClient(engine, name: "outwright-mac"), host: host)
                    app.capabilities = .mac
                    return app
                }
                let first = daemon()
                let second = daemon()
                let again = mac(first, host: FakeEngineHost(connections: [second]))
                await again.startEngine()
                await first.close()
                try await waitUntil("the daemon lost") { again.engineStatus == .gone }
                await again.sceneChanged(toActive: true).value
                #expect(again.engineStatus == .ready)
                #expect(await first.clientNames == ["outwright-mac"])
                #expect(await second.clientNames == ["outwright-mac"])

                let lost = daemon()
                let host = FakeEngineHost(connections: [daemon()])
                let front = mac(lost, host: host)
                front.reconnectDelays = [.milliseconds(1)]
                await front.startEngine()
                await lost.close()
                try await waitUntilAsync("the daemon reached again") { await host.connectionsGiven == 1 }
                try await waitUntil("ready") { front.engineStatus == .ready }

                let gone = daemon()
                let giving = mac(gone)
                giving.reconnectDelays = [.milliseconds(1), .milliseconds(1), .milliseconds(1)]
                await giving.startEngine()
                await gone.close()
                try await waitUntil("three attempts") { giving.engineReconnects == 3 }
                await giving.engineReconnect?.value
                #expect(giving.engineStatus == .gone)

                let quitting = daemon()
                let quitHost = FakeEngineHost(connections: [daemon()])
                let leaving = mac(quitting, host: quitHost)
                leaving.reconnectDelays = [waitLimit]
                await leaving.startEngine()
                await quitting.close()
                try await waitUntil("the attempts begun") { leaving.engineReconnect != nil }
                let attempts = leaving.engineReconnect
                leaving.closeSheetsForQuit()
                await attempts?.value
                #expect(leaving.engineReconnects == 0)
                #expect(await quitHost.connectionsGiven == 0)

                let phoneEngine = daemon()
                let phoneHost = FakeEngineHost(connections: [daemon()])
                let phone = AppModel(client: AppModel.engineClient(phoneEngine), host: phoneHost)
                phone.reconnectDelays = [.milliseconds(1)]
                await phone.startEngine()
                await phoneEngine.close()
                try await waitUntil("gone") { phone.engineStatus == .gone }
                await phone.engineReconnect?.value
                #expect(phone.engineStatus == .gone)
                #expect(await phoneHost.connectionsGiven == 0)
            }
            try await step("the Mac's settings are its parts, the main window has no settings entry, setup is brought in the main window, and the window opens at an account once") {
                let layout = SettingsLayout(sections: [], platform: .mac)
                #expect(layout.parts == [.general, .accounts, .devices, .about])
                var made = ""
                let world = try await MailWorld.make { mail in made = await mail.addAccount("anna@example.org") }
                defer { world.close() }
                let app = world.app
                app.capabilities = .mac
                let drawn = DrawnParts()
                let parts: [SettingsPart] = [.accounts, .general, .devices, .commandLine, .about]
                app.modules.settingsSections = parts.map { DrawnSection(part: $0, drawn: drawn) }
                let modular = SettingsLayout(sections: app.modules.settingsSections, platform: .mac)
                var windows: [NSWindow] = []
                for part in modular.parts {
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 2000), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = NSHostingView(rootView: Form {
                        SettingsPartView(app: app, part: part, layout: modular, platform: .mac, host: .constant(SettingsPartHost()))
                    })
                    windows.append(window)
                }
                try await world.until { drawn.parts.count == parts.count }
                #expect(drawn.parts == Set(parts))
                app.showSettings(account: nil)
                #expect(!app.isShowingSettings && app.settingsWindowRequests == 1)
                app.showSettings()
                #expect(app.settingsWindowRequests == 2 && !app.isShowingSettings)
                let phone = AppModel()
                phone.showSettings()
                #expect(phone.isShowingSettings && phone.settingsWindowRequests == 0)
                app.bringSetup()
                #expect(app.setup.isBringingSetup && app.mainWindowRequests == 1)
                let phoneBring = AppModel()
                phoneBring.bringSetup()
                #expect(phoneBring.setup.isBringingSetup && phoneBring.mainWindowRequests == 0)
                app.showSettings(account: made)
                #expect(app.takeSettingsPlace() == SettingsPlace(account: made, address: nil) && app.takeSettingsPlace() == nil)
                app.showSettings(account: made, address: "support@example.org")
                #expect(app.takeSettingsPlace() == SettingsPlace(account: made, address: "support@example.org"))
                withExtendedLifetime(windows) {}
            }
            try await step("settings open with no account and the daemon gone, and the signature page keeps what was typed at quit, loads when the engine is ready and never shows another account's") {
                let engine = ScriptedEngine()
                await engine.close()
                let gone = AppModel(client: AppModel.engineClient(engine, name: "outwright-mac"), host: FakeEngineHost())
                gone.capabilities = .mac
                gone.reconnectDelays = []
                await gone.startEngine()
                #expect(gone.engineStatus != .ready)
                gone.showSettings(account: "a-gone-account")
                #expect(gone.settingsWindowRequests == 1 && gone.settingsAccount == nil)
                let layout = SettingsLayout(sections: gone.modules.settingsSections, platform: .mac)
                #expect(Set(layout.parts).isSuperset(of: [.accounts, .general, .devices, .about]))
                gone.openPending()
                #expect(!gone.isPresenting)

                var (anna, bosse) = ("", "")
                let world = try await MailWorld.make { mail in
                    anna = await mail.addAccount("anna@example.org")
                    bosse = await mail.addAccount("bosse@example.org")
                }
                defer { world.close() }
                world.app.capabilities = .mac
                try await world.app.settings.setSignature("Anna", for: anna)
                try await world.app.settings.setSignature("Bosse", for: bosse)
                @MainActor func page(_ draft: SignatureDraft, account: String) -> NSWindow {
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = NSHostingView(rootView: Form { SignatureSettings(app: world.app, account: account, draft: draft) })
                    return window
                }
                world.app.engineSuspended = true
                let waiting = SignatureDraft(app: world.app, account: anna)
                let waitingWindow = page(waiting, account: anna)
                try await world.until { waiting.account != nil }
                #expect(waiting.read == nil)
                world.app.engineSuspended = false
                world.app.engineAnsweredAgain()
                try await world.until { waiting.read != nil }
                #expect(waiting.read == "Anna" && waiting.text == "Anna")
                let reads = TestGate()
                defer { reads.open() }
                let mail = world.mail
                await world.engine.setSettingsScript { request in
                    if request["operation"]?.string == "settings.get" { await reads.wait() }
                    return await mail.settingsAnswer(request)
                }
                waiting.account = bosse
                try await waitUntil("the read of his signature held") { reads.arrived > 0 }
                #expect(waiting.read == nil && waiting.text != "Anna")
                reads.open()
                try await world.until { waiting.read != nil }
                #expect(waiting.text == "Bosse")
                #expect(await world.mail.accountsFake.settings["signature.\(anna)"]?.string == "Anna")
                waiting.text = "Bosse, typed in Settings"
                world.app.closeSheetsForQuit()
                await world.app.prepareToQuit()
                #expect(await world.mail.accountsFake.settings["signature.\(bosse)"]?.string == "Bosse, typed in Settings")
                var kept = 0
                let host = NSHostingView(rootView: Color.clear.keepsOnLeaving { kept += 1 })
                host.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
                host.layoutSubtreeIfNeeded()
                QuitSheets.close()
                #expect(kept == 1)
                withExtendedLifetime((waitingWindow, host)) {}
            }
        }
    }
#endif
