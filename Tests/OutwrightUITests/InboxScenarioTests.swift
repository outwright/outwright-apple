// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

extension MailWorld {
    /// Ends what the world left waiting (an undo window's sleep) so nothing outlives the test.
    func close() { app.pendingMail.undo() }
}

/// The mail list, as one owner's session goes: paged, scoped, filtered, kept current by broadcasts,
/// selected and acted on, with the undo window and the engine's holds.
@MainActor @Suite struct InboxScenarioTests {
    private func shown(_ model: InboxModel) -> [String] {
        model.sections.flatMap(\.rows).map(\.id)
    }

    @Test(.scenario) func theListThroughAnOwnersSession() async throws {
        var anna = ""
        var bert = ""
        var annas: [String] = []
        var berts: [String] = []
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            bert = await mail.addAccount("bert@example.org")
            // Ten in Anna's Inbox, the 4th read, the 5th flagged, the 6th with a file.
            for number in 1...10 {
                annas.append(await mail.add(anna, unread: number != 4, flagged: number == 5))
            }
            await mail.attach(annas[5], name: "plan.pdf")
            for _ in 1...2 { berts.append(await mail.add(bert)) }
            await mail.add(anna, .drafts)
            await mail.add(anna, .trash)
        }
        defer { world.close() }
        let defaults = try #require(UserDefaults(suiteName: "inbox-scenario-\(UUID().uuidString)"))
        let model = InboxModel(app: world.app, scope: .allAccounts, defaults: defaults, page: 3, pagesHeld: 2)
        await model.settled()
        let newestFirst = Array((annas + berts).reversed())
        let annasInbox = await world.mail.folder(anna, .inbox)

        try await step("the first page, newest first") {
            #expect(shown(model) == Array(newestFirst.prefix(3)))
            #expect(model.sections.count == 1)
        }
        try await step("the end of the page reads the next, with no row twice") {
            await model.loadMore()
            #expect(shown(model) == Array(newestFirst.prefix(6)))
        }
        try await step("the window holds two pages: the top page is let go") {
            await model.loadMore()
            #expect(model.hasMoreAbove)
            #expect(shown(model) == Array(newestFirst[3..<9]))
        }
        try await step("back up, the page above is read again") {
            await model.loadAbove()
            #expect(!model.hasMoreAbove)
            #expect(shown(model) == Array(newestFirst.prefix(6)))
        }
        try await step("a list per scope, and the old one at once on return") {
            model.scope = .folder(annasInbox)
            await model.settled()
            #expect(shown(model) == Array(annas.reversed().prefix(3)))
            model.scope = .allAccounts
            #expect(shown(model).first == newestFirst.first, "the kept list is shown before the engine answers")
            await model.settled()
            #expect(shown(model) == Array(newestFirst.prefix(6)), "the list keeps the pages it had read")
        }
        try await step("a filter narrows the list, and clearing it brings it all back") {
            model.filter = .flagged
            await model.settled()
            #expect(shown(model) == [annas[4]])
            model.filter = .attachments
            await model.settled()
            #expect(shown(model) == [annas[5]])
            model.filter = .unread
            await model.settled()
            #expect(!shown(model).contains(annas[3]))
            model.filter = .all
            await model.settled()
            #expect(shown(model) == Array(newestFirst.prefix(6)), "the list keeps the pages it had read")
        }
        try await step("a broadcast adds a row at the top and removes one") {
            let fresh = await world.mail.add(bert, date: Date(timeIntervalSince1970: 1_900_000_000))
            let inbox = await world.mail.folder(bert, .inbox)
            await world.mail.remove(berts[0])
            await world.broadcast(
                MailBroadcast(account: bert, folder: inbox, added: [fresh], removed: [berts[0]], threads: ["t" + fresh.dropFirst()]))
            try await waitUntil("the new row listed") { shown(model).first == fresh }
            try await waitUntil("the removed row gone") { !shown(model).contains(berts[0]) }
            berts = [berts[1], fresh]
        }
        try await step("a broadcast naming more conversations than the list holds reads the list's pages, not each one") {
            let before = await world.commands("mail.list").count
            let many = (1...50).map { "t-elsewhere-\($0)" }
            defer { world.engine.release("mail.list") }
            world.engine.hold("mail.list")
            await world.broadcast(MailBroadcast(account: anna, folder: annasInbox, changed: [annas[0]], threads: many))
            try await world.engine.whenHeld("mail.list")
            world.engine.release("mail.list")
            await model.settled()
            let reads = await world.commands("mail.list").dropFirst(before)
            #expect(reads.allSatisfy { $0.params["threads"] == nil }, "the named conversations read one by one")
            #expect(!reads.isEmpty && reads.count <= 2)
        }
        try await step("a short list merges a broadcast naming more conversations than it holds but fewer than a page") {
            let inbox = await world.mail.folder(bert, .inbox)
            let short = InboxModel(app: world.app, scope: .folder(inbox), defaults: defaults, page: 50)
            await short.settled()
            let before = await world.commands("mail.list").count
            let few = (1...5).map { "t-short-\($0)" }
            defer { world.engine.release("mail.list") }
            world.engine.hold("mail.list")
            await world.broadcast(MailBroadcast(account: bert, folder: inbox, changed: [berts[0]], threads: few))
            try await world.engine.whenHeld("mail.list")
            world.engine.release("mail.list")
            await short.settled()
            let reads = await world.commands("mail.list").dropFirst(before)
            // The short list's own reads name its folder (the list of every Inbox names none).
            let its = reads.filter { $0.params["folder"] == inbox }
            #expect(!its.isEmpty && its.allSatisfy { $0.params["threads"] != nil }, "the short list read again instead of merging")
        }
        let three = Array(shown(model).prefix(3))
        try await step("selecting rows: two, all, then a row that leaves") {
            model.beginSelecting(three[0])
            model.toggleSelection(three[1])
            #expect(model.selection == [three[0], three[1]])
            model.selectAll()
            #expect(model.selection.isSuperset(of: three))
            model.endSelecting()
            #expect(!model.isSelecting)
        }
        try await step("flag and mark read act at once, with the right ids") {
            model.swipe(.leading, on: three[2])
            await model.settled()
            let marked = try #require(await world.commands("mail.mark").last)
            #expect(marked.params["ids"] == three[2])
            #expect(marked.params["flagged"] == "yes")
            model.markRead(Set([three[2]]), true)
            await model.settled()
            #expect(await world.commands("mail.mark").last?.params["read"] == "yes")
        }
        try await step("a delete waits in the undo window, and undo brings the row back") {
            model.swipe(.trailing, on: three[2])
            await model.settled()
            #expect(!shown(model).contains(three[2]))
            #expect(model.pending.current != nil)
            model.pending.undo()
            await model.settled()
            #expect(shown(model).contains(three[2]))
            #expect(await world.commands("mail.delete").isEmpty)
        }
        try await step("moving two selected rows to a folder is one command, the rows gone and the selection cleared") {
            model.beginSelecting(three[0])
            model.toggleSelection(three[1])
            let archive = await world.mail.folder(bert, .archive)
            model.moveSelected(to: archive)
            await model.settled()
            #expect(model.selection.isEmpty)
            #expect(!shown(model).contains(three[0]) && !shown(model).contains(three[1]))
            await model.pending.commit()
            #expect(await world.commands("mail.move").count == 1)
        }
        try await step("a second action waits behind a held first, in order") {
            defer { world.engine.release("mail.archive") }
            world.engine.hold("mail.archive")
            let rows = shown(model)
            model.archive([rows[0]])
            await model.settled()
            let pending = model.pending
            let first = Task { await pending.commit() }
            try await world.engine.whenHeld("mail.archive")
            model.archive([rows[1]])
            await model.settled()
            let second = Task { await pending.commit() }
            #expect(await world.commands("mail.archive").map { $0.params["ids"] } == [rows[0]])
            world.engine.release("mail.archive")
            _ = try await finished(first)
            _ = try await finished(second)
            #expect(await world.commands("mail.archive").map { $0.params["ids"] } == [rows[0], rows[1]])
        }
        try await step("a failing read says so, and a good one after it clears that") {
            await world.mail.fail("mail.list")
            model.reload()
            await model.settled()
            #expect(model.failed)
            await world.mail.succeed("mail.list")
            model.reload()
            await model.settled()
            #expect(!model.failed)
        }
        try await step("an empty list says why: filtered, an empty folder, nothing in Focused") {
            #expect(model.emptyState == nil)
            model.scope = .folder(await world.mail.folder(bert, .sent))
            await model.settled()
            #expect(model.emptyState == .noMail)
            model.filter = .flagged
            await model.settled()
            #expect(model.emptyState == .filtered)
            model.filter = .all
            model.scope = .allAccounts
            await model.settled()
            model.inboxClass = .other
            await model.settled()
            #expect(model.emptyState == .noMail)
            model.inboxClass = .focused
            await model.settled()
        }
        try await step("Other lists what is sorted into it and Focused leaves it out") {
            let newsletter = await world.mail.add(anna, subject: "This week in the garden", focus: .other)
            model.inboxClass = .other
            await model.settled()
            #expect(shown(model) == [newsletter])
            model.inboxClass = .focused
            await model.settled()
            #expect(!shown(model).contains(newsletter) && !shown(model).isEmpty)
            model.isFocusedInboxOn = false
            await model.settled()
            #expect(shown(model).contains(newsletter) && shown(model).count > 1, "with Focused Inbox off the Inbox shows both kinds")
            model.isFocusedInboxOn = true
            await model.settled()
            #expect(!shown(model).contains(newsletter))
        }
        try await step("the selection bar's counts follow the rows, and an empty list is never all selected") {
            let rows = shown(model)
            model.toggleSelection(rows[0])
            #expect(model.isSelecting && !model.allSelected)
            model.selectAll()
            #expect(model.allSelected)
            model.endSelecting()
            model.scope = .folder(await world.mail.folder(bert, .sent))
            await model.settled()
            #expect(!model.allSelected)
        }
    }
}
