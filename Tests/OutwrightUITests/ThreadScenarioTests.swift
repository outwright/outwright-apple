// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// A conversation as the owner reads it: what opening shows, pictures and links, the list's
/// unsubscribe, the bar's actions through the undo window, and what the engine tells meanwhile.
@MainActor @Suite struct ThreadScenarioTests {
    private func opened(_ world: MailWorld, _ ids: [String]) async -> ThreadModel {
        let model = ThreadModel(app: world.app, message: ids.last ?? "")
        await model.open()
        await model.settled()
        for id in ids where model.items.first(where: { $0.id == id })?.content == nil {
            await model.toggle(id)
            await model.settled()
        }
        return model
    }

    /// The meeting an invitation shows: an hour on 20 November 2026, from Maja Ek, open to a proposal.
    private static let meeting: JSONValue = .object([
        "id": .string("e5"), "calendar": .string("k1"), "start": .string("2026-11-20T09:00:00Z"),
        "end": .string("2026-11-20T10:00:00Z"), "title": .string("Planning"), "status": .string("confirmed"),
        "show_as": .string("busy"), "invitation": .bool(true), "response": .string("needsAction"),
        "can_propose": .bool(true), "organizer": .object(["email": .string("maja.ek@example.org")])
    ])

    private func item(_ model: ThreadModel, _ id: String) -> ThreadItem? {
        model.items.first { $0.id == id }
    }

    @Test(.scenario) func aConversationThroughAnOwnersSession() async throws {
        var anna = ""
        var talk: [String] = []
        var pictures = "", unreadable = "", listed: [String] = [], parted = ""
        var invited = "", attached = ""
        var drafted: [String] = [], reported: [String] = [], blocked: [String] = [], junked = "", trashed = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            // A conversation of three, the middle one marked phishing, with a Sent reply in it.
            for index in 0..<3 {
                let id = await mail.add(anna, subject: "Hej", thread: "talk", to: index == 0 ? "list@example.org" : nil)
                await mail.setBody(id, FakeMailEngine.Body(text: "text \(index)", phishing: index == 1))
                talk.append(id)
            }
            pictures = await mail.add(anna, subject: "Bilder", thread: "pics")
            await mail.setBody(pictures, FakeMailEngine.Body(
                html: #"<img src="https://example.org/a.png"><img src="cid:logo@example.org">"#,
                parts: [
                    FakeMailEngine.Part(name: "logo.png", type: "image/png", data: Data([1, 2]), contentID: "<logo@example.org>"),
                    FakeMailEngine.Part(name: "plan.pdf")
                ]))
            unreadable = await mail.add(anna, subject: "Kryptat", thread: "enc")
            await mail.setBody(unreadable, FakeMailEngine.Body(protection: ["decryption": .string("unreadable")]))
            for kind in ["mail", "link"] {
                let id = await mail.add(anna, subject: "Weekly", thread: "list-\(kind)")
                await mail.setBody(id, FakeMailEngine.Body(
                    text: "issue", unsubscribe: .init(kind: kind, list: "News \(kind)", link: "https://example.org/leave", key: "key-\(kind)")))
                listed.append(id)
            }
            parted = await mail.add(anna, subject: "Protokoll", thread: "parted")
            await mail.setBody(parted, FakeMailEngine.Body(text: "See the minutes.", fromParts: true))
            attached = await mail.add(anna, subject: "Faktura", thread: "bill")
            await mail.setBody(attached, FakeMailEngine.Body(parts: [FakeMailEngine.Part(name: "faktura.pdf")]))
            invited = await mail.add(anna, subject: "Invitation: Planning", thread: "meeting", from: "maja.ek@example.org")
            let meeting = Self.meeting
            await mail.setInvitation(invited, .object(["method": .string("request"), "shown": .bool(true), "can_answer": .bool(true), "event": meeting]))
            await mail.setEvents([meeting], calendars: [.object(["id": .string("k1"), "name": .string("Work")])])
            for name in ["delete", "report", "block", "undone"] {
                let id = await mail.add(anna, subject: name, thread: "act-\(name)")
                await mail.setBody(id, FakeMailEngine.Body(text: name))
                drafted.append(id)
            }
            reported = [drafted[1]]
            blocked = [drafted[2]]
            junked = await mail.add(anna, .junk, thread: "junk")
            trashed = await mail.add(anna, .trash, thread: "trash")
        }
        defer { world.close() }
        let inbox = await world.mail.folder(anna, .inbox)
        var model = await opened(world, talk)

        try await step("opening shows the newest expanded, the others folded, and reads the conversation") {
            model = ThreadModel(app: world.app, message: talk[2])
            await model.open()
            await model.settled()
            #expect(model.items.map(\.id) == talk)
            #expect(model.items.map(\.isExpanded) == [false, false, true])
            #expect(model.items.last?.content?.text == "text 2")
            for id in talk { #expect(await world.mail.message(id)?.unread == false) }
            await model.toggle(talk[0])
            #expect(item(model, talk[0])?.content?.text == "text 0")
        }
        try await step("a message is read once however often it is opened and closed") {
            let before = await world.commands("mail.read").count
            await model.toggle(talk[0])
            await model.toggle(talk[0])
            #expect(await world.commands("mail.read").count == before)
        }
        try await step("the header says who it was to: you, others, a Bcc, and the details open one at a time") {
            let first = try #require(item(model, talk[0]))
            #expect(model.recipients(of: first) == .others(["list@example.org"]))
            let last = try #require(item(model, talk[2]))
            #expect(model.recipients(of: last) == .you)
            model.toggleDetails(talk[0])
            #expect(item(model, talk[0])?.showsDetails == true)
            #expect(item(model, talk[1])?.showsDetails == false)
            await model.toggle(talk[0])
            #expect(item(model, talk[0])?.showsDetails == false, "folding closes them")
        }
        try await step("flag, unread and read follow the engine, and a failure shows until the next one that works") {
            await world.mail.fail("mail.mark")
            model.toggleFlag()
            await model.settled()
            #expect(model.failed)
            await world.mail.succeed("mail.mark")
            model.toggleFlag()
            await model.settled()
            #expect(!model.failed)
            #expect(model.markUnread() == .close)
            await model.settled()
            #expect(await world.mail.message(talk[2])?.unread == true)
            model.markRead()
            await model.settled()
            #expect(model.items.allSatisfy { !$0.row.unread })
        }
        try await step("the sender is sorted to Other, naming the sender not the owner") {
            model.setInboxClass(.other)
            await model.settled()
            #expect(await world.commands("mail.focus").map { $0.params["to"] } == ["other"])
            #expect(model.latest?.focus == .other)
        }
        try await step("only the marked message is phishing, and its links warn") {
            await model.toggle(talk[1])
            let marks = talk.map { item(model, $0)?.content?.phishing }
            #expect(marks == [false, true, false])
            let url = try #require(URL(string: "https://example.org/login"))
            #expect(model.linkTarget(url, in: talk[1]).phishing)
            #expect(!model.linkTarget(url, in: talk[0]).phishing)
        }
        try await step("Not phishing clears at once, reports after the window; undone, the warning is back") {
            model.notPhishing(talk[1])
            #expect(item(model, talk[1])?.content?.phishing == false)
            await model.settled()
            world.app.pendingMail.undo()
            #expect(item(model, talk[1])?.content?.phishing == true)
            model.notPhishing(talk[1])
            await model.settled()
            await world.app.pendingMail.commit()
            let sent = try #require(await world.commands("mail.report").last)
            #expect(sent.params["ids"] == talk[1] && sent.params["notJunk"] == "yes")
            #expect(!model.isGone)
        }
        try await step("a body with pictures: remote ones shut until asked, cid ones fetched, other parts listed as files") {
            let pics = await opened(world, [pictures])
            let content = try #require(pics.items.last?.content)
            #expect(content.hasRemotePictures)
            #expect(pics.items.last?.allowsRemote == false)
            #expect(content.pictures[CIDSchemeHandler.normalize("logo@example.org")]?.data == Data([1, 2]))
            #expect(content.files.map(\.name) == ["plan.pdf"])
            pics.allowPictures(pictures)
            #expect(pics.items.last?.allowsRemote == true)
        }
        try await step("an unreadable message says so") {
            let sealed = await opened(world, [unreadable])
            #expect(sealed.items.last?.content?.isUnreadable == true)
        }
        try await step("a message shown from its parts gets its attachments when the engine says the whole came") {
            let partial = await opened(world, [parted])
            #expect(partial.items.last?.content?.attachments.isEmpty == true)
            await world.mail.setBody(
                parted, FakeMailEngine.Body(text: "See the minutes.", parts: [FakeMailEngine.Part(name: "minutes.pdf")]))
            await world.broadcast(MailBroadcast(account: anna, folder: inbox, changed: [parted]))
            try await waitUntil("the attachment listed") { partial.items.last?.content?.attachments.count == 1 }
            #expect(partial.items.last?.content?.attachments.map(\.name) == ["minutes.pdf"])
        }
        try await step("a list message offers to unsubscribe: working, then done; a link kind goes to its page") {
            let mailKind = await opened(world, [listed[0]])
            defer { world.engine.release("mail.unsubscribe") }
            world.engine.hold("mail.unsubscribe")
            #expect(mailKind.unsubscribe(listed[0]) == nil)
            #expect(mailKind.unsubscribing[listed[0]] == .working)
            try await world.engine.whenHeld("mail.unsubscribe")
            world.engine.release("mail.unsubscribe")
            await mailKind.settled()
            #expect(mailKind.items.last?.content?.unsubscribe?.done == true)
            let linkKind = await opened(world, [listed[1]])
            #expect(linkKind.unsubscribe(listed[1]) == URL(string: "https://example.org/leave"))
            #expect(await world.commands("mail.unsubscribe").count == 1)
        }
        try await step("an attachment is fetched once while tapped, and one the engine cannot give is said") {
            let fetching = AttachmentFetching()
            defer { world.engine.release("mail.attachment") }
            world.engine.hold("mail.attachment")
            let first = Task { await fetching.fetch(0, of: attached, from: world.app) }
            try await world.engine.whenHeld("mail.attachment")
            #expect(fetching.isFetching(0))
            #expect(await fetching.fetch(0, of: attached, from: world.app) == nil, "a tap meanwhile fetches nothing more")
            world.engine.release("mail.attachment")
            let data = try #require(try await finished(first).get())
            #expect(data.name == "faktura.pdf")
            #expect(!fetching.isFetching(0))
            await world.mail.fail("mail.attachment")
            #expect(await fetching.fetch(0, of: attached, from: world.app) == nil)
            #expect(fetching.unavailable)
            await world.mail.succeed("mail.attachment")
        }
        try await step("an invitation shows its card, answers as chosen, and proposes a new time") {
            let card = InvitationCardModel(app: world.app, message: invited)
            await card.reload()
            #expect(card.isShown && card.title == "Planning" && card.canPropose)
            try await card.answer(.tentative, sendReply: true, forOccurrence: false, comment: "Maybe")
            let sent = try #require(await world.commands("calendar.respond").last)
            #expect(sent.params["answer"] == "tentative" && sent.params["send"] == "yes")
            let held = try #require(card.event)
            var proposal = ProposeTimeModel(event: held, scope: .event, phone: card.phone)
            proposal.start = held.start.addingTimeInterval(3_600)
            proposal.end = held.end.addingTimeInterval(3_600)
            try await card.propose(proposal)
            #expect(await world.commands("calendar.propose").count == 1)
        }
        try await step("a reply told while open joins the conversation and is read") {
            let reply = await world.mail.add(anna, subject: "Hej", thread: "talk")
            await model.follow(reply)
            await model.settled()
            #expect(model.items.map(\.id) == talk + [reply])
            #expect(await world.mail.message(reply)?.unread == false)
        }
        try await step("a broadcast naming the conversation reads its rows again") {
            await world.mail.setFlagged(talk[1], true)
            await world.broadcast(MailBroadcast(account: anna, folder: inbox, changed: [talk[1]]))
            try await waitUntil("the flag shown") { item(model, talk[1])?.row.flagged == true }
        }
        try await step("delete, report and block wait out the undo window, then reach the engine; undo sends nothing") {
            let deleting = await opened(world, [drafted[0]])
            deleting.delete()
            await deleting.settled()
            #expect(deleting.isGone)
            #expect(world.app.pendingMail.hidden == [drafted[0]])
            #expect(await world.mail.message(drafted[0])?.folder == inbox)
            await world.app.pendingMail.commit()
            #expect(await world.mail.message(drafted[0])?.folder == world.mail.folder(anna, .trash))

            let reporting = await opened(world, reported)
            reporting.report(.phishing)
            await reporting.settled()
            #expect(await world.commands("mail.report").count == 1, "nothing reaches the engine in the window")
            await world.app.pendingMail.commit()
            #expect(await world.commands("mail.report").last?.params["phishing"] == "yes")

            let undone = await opened(world, [drafted[3]])
            undone.blockSender()
            await undone.settled()
            world.app.pendingMail.undo()
            await world.app.pendingMail.commit()
            #expect(await world.commands("mail.block").isEmpty, "undone, nothing sent")

            let blocking = await opened(world, blocked)
            #expect(blocking.canBlockSender)
            blocking.blockSender()
            await blocking.settled()
            await world.app.pendingMail.commit()
            #expect(await world.mail.blocked.map(\.address) == ["bo@example.org"])
        }
        try await step("opened from Junk it says so and Not junk moves it to the Inbox; in Trash delete asks first") {
            let fromJunk = await opened(world, [junked])
            #expect(fromJunk.isInJunk)
            fromJunk.notJunk()
            await world.app.pendingMail.commit()
            #expect(await world.mail.message(junked)?.folder == inbox)
            let inTrash = await opened(world, [trashed])
            #expect(inTrash.deleteNeedsConfirmation)
            inTrash.deleteForGood()
            await inTrash.settled()
            #expect(inTrash.isGone)
            #expect(await world.mail.message(trashed) == nil)
        }
    }
}
