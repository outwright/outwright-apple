// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// A conversation read from the engine: what it shows, what opening it does, and the bar's actions.
@MainActor @Suite struct ThreadModelTests {
    /// Three messages of one conversation in the Inbox, a minute apart, from bo@example.org.
    private func threadOfThree(_ more: (FakeMailEngine, String) async -> Void = { _, _ in })
        async throws -> (MailWorld, String, [String]) {
        var account = ""
        var ids: [String] = []
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            for index in 0..<3 {
                let id = await mail.add(account, subject: "Hej", thread: "t")
                await mail.setBody(id, FakeMailEngine.Body(text: "text \(index)"))
                ids.append(id)
            }
            await more(mail, account)
        }
        return (world, account, ids)
    }

    private func opened(_ world: MailWorld, _ id: String) async -> ThreadModel {
        let model = ThreadModel(app: world.app, message: id)
        await model.open()
        await model.settled()
        return model
    }

    /// An open cancelled while its reads are under way (the conversation left before it answered)
    /// shows no failure: the engine ends a cancelled read with an error, which is no fault.
    @Test func aCancelledOpenShowsNoFailure() async throws {
        let (world, _, ids) = try await threadOfThree()
        for command in ["mail.rows", "mail.read"] {
            await world.mail.hold(command)
            let model = ThreadModel(app: world.app, message: ids[2])
            let opening = Task { await model.open() }
            try await world.mail.whenHeld(command)
            opening.cancel()
            await world.mail.release(command)
            await opening.value
            #expect(!model.failed, "\(command)")
            #expect(!model.items.contains { $0.failed }, "\(command)")
        }
    }

    /// Opened from the list, the conversation shows its header from the list's row at once, before
    /// the engine has answered anything; what it reads then takes its place.
    @Test func testOpenDrawsHeaderFromRow() async throws {
        let (world, _, ids) = try await threadOfThree()
        let inbox = InboxModel(
            app: world.app, scope: .allAccounts,
            defaults: try #require(UserDefaults(suiteName: "seed-\(UUID().uuidString)")))
        await inbox.settled()
        let row = try #require(inbox.row(ids[2]))
        await world.mail.hold("mail.rows")
        let model = ThreadModel(app: world.app, message: row.id, seed: row)
        #expect(model.subject == "Hej")
        #expect(model.items.map(\.row) == [row])
        #expect(model.items.first?.row.from == row.from)
        #expect(model.items.first?.row.date == row.date)
        #expect(model.items.first?.isExpanded == true)
        let opening = Task { await model.open() }
        // While the engine has not answered, the header is still the row's.
        try await world.mail.whenHeld("mail.rows")
        #expect(model.items.map(\.row) == [row])
        await world.mail.release("mail.rows")
        await opening.value
        await model.settled()
        #expect(model.items.map(\.id) == ids)
        #expect(model.items.last?.content != nil)
    }

    /// A reply told while the app goes to the background (the engine suspended) is no failure of the
    /// conversation: it joins the conversation on the return to the front.
    @Test func aReplyToldWhileSuspendedJoinsOnTheReturn() async throws {
        var account = ""
        var first = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            first = await mail.add(account, subject: "Fråga", thread: "t-q")
        }
        let model = await opened(world, first)
        await world.app.sceneChanged(toActive: false, grace: .milliseconds(10)).value
        let reply = await world.mail.add(account, subject: "Sv: Fråga", thread: "t-q")
        let inbox = await world.mail.folder(account, .inbox)
        // Its unread count marks when the app has taken the broadcast and handed it to the conversation.
        await world.broadcast(MailBroadcast(account: account, folder: inbox, added: [reply], threads: ["t-q"], unread: 917))
        try await waitUntil("the broadcast taken") { world.app.engineFolders.first { $0.id == inbox }?.unread == 917 }
        await model.settled()
        #expect(!model.failed)
        await world.app.sceneChanged(toActive: true).value
        try await waitUntil { model.items.contains { $0.id == reply } }
        await model.settled()
        #expect(model.items.map(\.id) == [first, reply])
        #expect(!model.failed)
    }

    @Test func latestExpandedOthersCollapsed() async throws {
        let (world, _, ids) = try await threadOfThree()
        let model = await opened(world, ids[0])
        #expect(model.items.map(\.id) == ids)
        #expect(model.items.map(\.isExpanded) == [false, false, true])
        #expect(model.items.last?.content?.text == "text 2")
        await model.toggle(ids[0])
        #expect(model.items.first?.isExpanded == true)
        #expect(model.items.first?.content?.text == "text 0")
    }

    @Test func subjectIsTheOpenedOneOnceTheBodyIsRead() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            id = await mail.add(account, subject: "...")
            await mail.setBody(id, FakeMailEngine.Body(subject: "The real subject"))
        }
        let model = await opened(world, id)
        #expect(model.subject == "The real subject")
        #expect(model.items.first?.row.subject == "The real subject")
    }

    @Test func markedReadOnOpen() async throws {
        let (world, _, ids) = try await threadOfThree()
        let model = await opened(world, ids[1])
        for id in ids {
            #expect(await world.mail.message(id)?.unread == false)
        }
        #expect(model.items.allSatisfy { !$0.row.unread })
    }

    @Test func movingToOtherSortsTheSender() async throws {
        let (world, _, ids) = try await threadOfThree()
        let model = await opened(world, ids[2])
        model.setInboxClass(.other)
        await model.settled()
        let focus = await world.commands("mail.focus")
        #expect(focus.map { $0.params["to"] } == ["other"])
        #expect(await world.mail.message(ids[0])?.focus == .other)
        #expect(model.latest?.focus == .other)
    }

    @Test func moveToOtherSortsTheSenderNotTheOwner() async throws {
        var first = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            first = await mail.add(account, thread: "t", from: "bo@example.org")
            // The owner's own answer is the newest message of the conversation.
            await mail.add(account, .sent, thread: "t", from: "anna@example.org")
        }
        let model = await opened(world, first)
        model.setInboxClass(.other)
        await model.settled()
        #expect(await world.commands("mail.focus").map { $0.params["message"] } == [first])
    }

    /// Mail the owner sent from one of the account's extra addresses is the owner's too: the
    /// sender sorted is the one who wrote to them.
    @Test func moveToOtherSortsTheSenderNotTheOwnersExtraAddress() async throws {
        var first = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            await mail.changeAccounts { $0.change(account) { $0.senders = ["info@example.org"] } }
            first = await mail.add(account, thread: "t", from: "bo@example.org")
            await mail.add(account, .sent, thread: "t", from: "INFO@example.org")
        }
        await world.app.reloadEngineAccounts()
        let model = await opened(world, first)
        model.setInboxClass(.other)
        await model.settled()
        #expect(await world.commands("mail.focus").map { $0.params["message"] } == [first])
    }

    /// Mail to one of the account's extra addresses is to the owner.
    @Test func mailToAnExtraAddressIsToYou() async throws {
        var first = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            await mail.changeAccounts { $0.change(account) { $0.senders = ["info@example.org"] } }
            first = await mail.add(account, thread: "t", from: "bo@example.org", to: "Info@example.org")
        }
        await world.app.reloadEngineAccounts()
        let model = await opened(world, first)
        #expect(model.recipients(of: try #require(model.items.first)) == .you)
    }

    @Test func markUnreadMarksTheLatestAndAsksToClose() async throws {
        let (world, _, ids) = try await threadOfThree()
        let model = await opened(world, ids[2])
        #expect(model.markUnread() == .close)
        await model.settled()
        #expect(await world.mail.message(ids[2])?.unread == true)
        #expect(await world.mail.message(ids[1])?.unread == false)
    }

    @Test func markReadMarksTheConversationReadAgain() async throws {
        let (world, _, ids) = try await threadOfThree()
        let model = await opened(world, ids[2])
        model.markUnread()
        await model.settled()
        model.markRead()
        await model.settled()
        #expect(await world.mail.message(ids[2])?.unread == false)
        #expect(model.items.allSatisfy { !$0.row.unread })
    }

    @Test func deleteArchiveJunkAndMoveWaitOutTheUndoWindow() async throws {
        for act in ["delete", "archive", "junk", "move"] {
            var sent = ""
            let (world, account, ids) = try await threadOfThree { mail, account in
                sent = await mail.add(account, .sent, thread: "t")
            }
            let model = await opened(world, ids[2])
            switch act {
            case "delete": model.delete()
            case "archive": model.archive()
            case "junk": model.report(.junk)
            default: model.move(to: await world.mail.folder(account, .archive))
            }
            await model.settled()
            #expect(model.isGone, "\(act)")
            #expect(world.app.pendingMail.hidden == Set(ids), "\(act)")
            #expect(await world.mail.message(ids[2])?.folder == world.mail.folder(account, .inbox))
            await world.app.pendingMail.commit()
            let kind: MailFolderKind = ["delete": .trash, "archive": .archive, "junk": .junk][act] ?? .archive
            for id in ids {
                #expect(await world.mail.message(id)?.folder == world.mail.folder(account, kind), "\(act)")
            }
            #expect(await world.mail.message(sent)?.folder == world.mail.folder(account, .sent))
        }
    }

    /// Report junk and Report phishing go to the engine as reports, after the undo window, and
    /// Undo in the window sends nothing.
    @Test func reportJunkAndPhishingAreReportsAfterTheUndoWindow() async throws {
        for kind in [MailReport.junk, .phishing] {
            let (world, account, ids) = try await threadOfThree { _, _ in }
            let model = await opened(world, ids[2])
            model.report(kind)
            await model.settled()
            #expect(model.isGone)
            #expect(await world.commands("mail.report").isEmpty, "nothing reaches the engine in the window")
            await world.app.pendingMail.commit()
            let sent = try #require(await world.commands("mail.report").last)
            #expect(Set((sent.params["ids"] ?? "").split(separator: ",").map(String.init)) == Set(ids))
            #expect(sent.params["phishing"] == (kind == .phishing ? "yes" : nil))
            for id in ids {
                #expect(await world.mail.message(id)?.folder == world.mail.folder(account, .junk))
            }
        }
        let (world, _, ids) = try await threadOfThree { _, _ in }
        let model = await opened(world, ids[2])
        model.report(.phishing)
        await model.settled()
        world.app.pendingMail.undo()
        await world.app.pendingMail.commit()
        #expect(await world.commands("mail.report").isEmpty, "undone in the window, nothing sent")
    }

    /// Opened from Junk the conversation says so (its links and pictures are kept shut), and Not junk
    /// moves it to the Inbox; opened anywhere else it is ordinary mail.
    @Test func notJunkMovesTheConversationOfJunkToTheInbox() async throws {
        var account = ""
        var junked = ""
        var inbox = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            junked = await mail.add(account, .junk, thread: "j")
            inbox = await mail.add(account, thread: "i")
        }
        #expect(!(await opened(world, inbox)).isInJunk)
        let model = await opened(world, junked)
        #expect(model.isInJunk)
        model.notJunk()
        await world.app.pendingMail.commit()
        #expect(await world.mail.message(junked)?.folder == world.mail.folder(account, .inbox))
        #expect(await world.commands("mail.report").last?.params["notJunk"] == "yes")
    }

    @Test func trashAndJunkCopiesAreHiddenUnlessOpenedThere() async throws {
        var trashed = ""
        var junked = ""
        let (world, _, ids) = try await threadOfThree { mail, account in
            trashed = await mail.add(account, .trash, thread: "t")
            junked = await mail.add(account, .junk, thread: "t")
        }
        #expect((await opened(world, ids[0])).items.map(\.id) == ids)
        let fromTrash = await opened(world, trashed)
        #expect(Set(fromTrash.items.map(\.id)) == Set(ids + [trashed, junked]))
    }

    @Test func toYouOnlyWhenTheOwnerIsARecipient() async throws {
        var mine = ""
        var list = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            mine = await mail.add(account, to: "Anna@Example.org")
            list = await mail.add(account, to: "list@example.org")
        }
        let model = await opened(world, mine)
        #expect(model.recipients(of: try #require(model.items.first)) == .you)
        let other = await opened(world, list)
        #expect(other.recipients(of: try #require(other.items.first)) == .others(["list@example.org"]))
    }

    @Test func recipientGroupsSplitToAndCc() {
        let groups = RecipientGroups(
            to: [MailAddress(email: "a@example.org"), MailAddress(email: "b@example.org")],
            cc: [MailAddress(email: "c@example.org")])
        #expect(groups.to.map(\.email) == ["a@example.org", "b@example.org"])
        #expect(groups.cc.map(\.email) == ["c@example.org"])
    }

    /// A sent message opened to its recipients lists who it went to as Bcc; one without has none (#152).
    @Test func aSentMessageShowsItsBcc() async throws {
        var sent = "", plain = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            sent = await mail.add(account, .sent, from: "anna@example.org", to: "bo@example.org")
            await mail.setBody(sent, FakeMailEngine.Body(bcc: ["dee@example.org"]))
            plain = await mail.add(account, to: "anna@example.org")
        }
        let model = await opened(world, sent)
        #expect(model.recipientGroups(of: try #require(model.items.first)).bcc.map(\.email) == ["dee@example.org"])
        let other = await opened(world, plain)
        #expect(other.recipientGroups(of: try #require(other.items.first)).bcc.isEmpty)
    }

    @Test func recipientGroupsCapAtOneHundred() {
        let many = (0..<150).map { MailAddress(email: "p\($0)@example.org") }
        let groups = RecipientGroups(to: many, cc: many)
        #expect(groups.to.count == 100 && groups.cc.count == 100)
    }

    @Test func detailsOpenOnOneMessageAndCloseWhenItFolds() async throws {
        let (world, _, ids) = try await threadOfThree()
        let model = await opened(world, ids[0])
        let first = ids[0]
        let other = ids[1]
        await model.toggle(first)
        if !(model.items.first { $0.id == first }?.isExpanded ?? false) { await model.toggle(first) }
        model.toggleDetails(first)
        #expect(model.items.first { $0.id == first }?.showsDetails == true)
        #expect(model.items.first { $0.id == other }?.showsDetails == false)
        await model.toggle(first)
        #expect(model.items.first { $0.id == first }?.showsDetails == false)
        await model.toggle(first)
        model.toggleDetails(first)
        model.toggleDetails(first)
        #expect(model.items.first { $0.id == first }?.showsDetails == false)
    }

    @Test func moveTargetsShowSubfoldersUnderTheirParent() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            let economy = await mail.addFolder(account, "Ekonomi")
            await mail.addFolder(account, "BDD", parent: economy)
            id = await mail.add(account)
        }
        let model = await opened(world, id)
        let others = model.folders().filter { $0.folder.kind == .other }
        #expect(others.map(\.folder.name) == ["Ekonomi", "BDD"])
        #expect(others.map(\.depth) == [0, 1])
        #expect(!model.folders().contains { $0.folder.kind == .inbox })
    }

    /// #18: a message is loading until its text is read, not only until it was asked for.
    @Test func aMessageIsLoadingUntilItsTextIsRead() async throws {
        let (world, _, ids) = try await threadOfThree()
        let model = ThreadModel(app: world.app, message: ids[2])
        final class Seen: @unchecked Sendable { var loading: [Bool] = [] }
        let seen = Seen()
        let script = world.mail.script
        await world.engine.setScript { request, chosen in
            if request.command == "mail.read" {
                await MainActor.run { seen.loading.append(model.items.last?.isLoading ?? false) }
            }
            return await script(request, chosen)
        }
        await model.open()
        #expect(seen.loading == [true])
        #expect(model.items.last?.isLoading == false)
        #expect(model.items.last?.content != nil)
    }

    /// A message closed and opened again while it is read is read once.
    @Test func aMessageReopenedWhileItIsReadIsReadOnce() async throws {
        let (world, _, ids) = try await threadOfThree()
        let model = ThreadModel(app: world.app, message: ids[2])
        let script = world.mail.script
        await world.engine.setScript { request, chosen in
            if request.command == "mail.read" {
                await model.toggle(ids[2])
                await model.toggle(ids[2])
            }
            return await script(request, chosen)
        }
        await model.open()
        #expect(await world.commands("mail.read").count == 1)
    }

    /// #18: a failed action is no longer reported once a later one goes through.
    @Test func aFailureIsClearedByTheNextActionThatWorks() async throws {
        let (world, _, ids) = try await threadOfThree()
        let model = await opened(world, ids[2])
        await world.mail.fail("mail.mark")
        model.toggleFlag()
        await model.settled()
        #expect(model.failed)
        await world.mail.succeed("mail.mark")
        model.toggleFlag()
        await model.settled()
        #expect(!model.failed)
    }

    /// Changing how a sender is sorted clears an earlier failure too.
    @Test func sortingASenderClearsAnEarlierFailure() async throws {
        let (world, _, ids) = try await threadOfThree()
        let model = await opened(world, ids[2])
        await world.mail.fail("mail.mark")
        model.toggleFlag()
        await model.settled()
        #expect(model.failed)
        model.setInboxClass(.other)
        await model.settled()
        #expect(!model.failed)
    }

    @Test func aReplyJoinsTheOpenConversationAndKeepsWhatTheOwnerOpened() async throws {
        let (world, account, ids) = try await threadOfThree()
        let model = await opened(world, ids[2])
        await model.toggle(ids[0])
        let reply = await world.mail.add(account, subject: "Hej", thread: "t")
        await model.follow(reply)
        await model.settled()
        #expect(model.items.map(\.id) == ids + [reply])
        #expect(model.items.first?.isExpanded == true)
        #expect(model.items.last?.isExpanded == true)
        #expect(await world.mail.message(reply)?.unread == false)
    }

    /// A broadcast naming the conversation's mail reads its rows again.
    @Test func aBroadcastAboutTheConversationReadsItAgain() async throws {
        let (world, account, ids) = try await threadOfThree()
        let model = await opened(world, ids[2])
        await world.mail.setFlagged(ids[1], true)
        await world.broadcast(MailBroadcast(account: account, folder: world.mail.folder(account, .inbox), changed: [ids[1]]))
        try await waitUntil { model.items.first { $0.id == ids[1] }?.row.flagged == true }
        #expect(model.items.first { $0.id == ids[1] }?.row.flagged == true)
    }

    /// A message shown from its parts (its text first, its whole message still on its way) shows its
    /// attachments once the whole message came: the engine's broadcast naming it reads it again.
    @Test func testMessageShownFromParts() async throws {
        var account = ""
        var id = ""
        let world = try await MailWorld.make { mail in
            account = await mail.addAccount("anna@example.org")
            id = await mail.add(account, subject: "Minutes")
            await mail.setBody(id, FakeMailEngine.Body(text: "See the minutes.", fromParts: true))
        }
        let model = await opened(world, id)
        #expect(model.items.last?.content?.text == "See the minutes.")
        #expect(model.items.last?.content?.attachments.isEmpty == true)
        await world.mail.setBody(
            id, FakeMailEngine.Body(text: "See the minutes.", parts: [FakeMailEngine.Part(name: "minutes.pdf")]))
        await world.broadcast(MailBroadcast(account: account, folder: world.mail.folder(account, .inbox), changed: [id]))
        try await waitUntil { model.items.last?.content?.attachments.count == 1 }
        #expect(model.items.last?.content?.attachments.map(\.name) == ["minutes.pdf"])
        #expect(model.items.last?.content?.text == "See the minutes.")
    }

    /// In Trash, Delete is for good and asks first; anywhere else it doesn't.
    @Test func deleteAsksFirstOnlyInTrash() async throws {
        var trashed = ""
        var kept = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            trashed = await mail.add(account, .trash, thread: "x")
            kept = await mail.add(account, thread: "y")
        }
        let inTrash = await opened(world, trashed)
        let inInbox = await opened(world, kept)
        #expect(inTrash.deleteNeedsConfirmation)
        #expect(!inInbox.deleteNeedsConfirmation)
        inTrash.deleteForGood()
        await inTrash.settled()
        #expect(inTrash.isGone)
        #expect(await world.mail.message(trashed) == nil)
    }

    /// Decrypted text nobody vouches for (it may have been changed on the way) never fetches
    /// pictures: neither the bar is offered nor does Download pictures take.
    @Test func picturesStayShutOnDecryptedContentWithoutIntegrity() async throws {
        for integrity in [false, true] {
            var id = ""
            let world = try await MailWorld.make { mail in
                let account = await mail.addAccount("anna@example.org")
                id = await mail.add(account)
                await mail.setBody(id, FakeMailEngine.Body(
                    html: #"<img src="https://example.org/a.png">"#,
                    protection: ["decryption": .string("decrypted"), "allows_remote_content": .bool(integrity)]))
            }
            let model = await opened(world, id)
            #expect(model.items.last?.content?.hasRemotePictures == true)
            #expect(model.items.last?.content?.offersRemotePictures == integrity)
            model.allowPictures(id)
            #expect(model.items.last?.allowsRemote == integrity)
        }
    }

    /// The pictures the HTML shows by `cid:` are fetched for it, and not listed beside it.
    @Test func cidPicturesAreFetchedForTheBody() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            id = await mail.add(account)
            await mail.setBody(id, FakeMailEngine.Body(
                html: #"<img src="cid:logo@example.org">"#,
                parts: [
                    FakeMailEngine.Part(name: "logo.png", type: "image/png", data: Data([1, 2]), contentID: "<logo@example.org>"),
                    FakeMailEngine.Part(name: "plan.pdf")
                ]))
        }
        let model = await opened(world, id)
        let content = try #require(model.items.last?.content)
        #expect(content.pictures[CIDSchemeHandler.normalize("logo@example.org")]?.data == Data([1, 2]))
        #expect(content.files.map(\.name) == ["plan.pdf"])
    }

    /// The message's text shows before its `cid:` pictures have come, and the pictures are fetched
    /// several at a time, not one after another; meanwhile they are not listed as files.
    @Test func testBodyShowsBeforePictures() async throws {
        var id = ""
        let count = 6
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            id = await mail.add(account)
            let html = (0..<count).map { #"<img src="cid:p\#($0)@example.org">"# }.joined()
            let parts = (0..<count).map {
                FakeMailEngine.Part(name: "p\($0).png", type: "image/png", data: Data([1]), contentID: "<p\($0)@example.org>")
            }
            await mail.setBody(id, FakeMailEngine.Body(html: html, parts: parts))
        }
        await world.mail.hold("mail.attachment", times: count)
        let model = ThreadModel(app: world.app, message: id)
        let opening = Task { await model.open() }
        try await world.mail.whenHeld("mail.attachment")
        try await world.until { await world.commands("mail.attachment").count >= 4 }
        #expect(model.items.last?.content?.html != nil, "the text shows while the pictures come")
        #expect(model.items.last?.content?.files.isEmpty == true)
        await world.mail.release("mail.attachment")
        await opening.value
        await model.settled()
        #expect(model.items.last?.content?.pictures.count == count)
        #expect(model.items.last?.content?.files.isEmpty == true)
    }

    /// A message's pictures are fetched a few at a time: while four are under way, no fifth is
    /// begun. The fetches begin on the main actor, so when the test, there too, first sees any
    /// begun, every fetch the product begins before it waits for one to end has been begun.
    @Test func picturesAreFetchedFourAtATime() async throws {
        let world = try await MailWorld.make { _ in }
        let parts = (0..<6).map {
            MailPart(index: $0, name: "p\($0).png", type: "image/png", size: 1, contentID: "<p\($0)@example.org>")
        }
        let gate = TestGate()
        defer { gate.open() }
        let begun = Begun()
        let fetching = Task {
            await MessageContent.fetchPictures(parts, of: "m1", from: world.app) { index in
                begun.indexes.append(index)
                return {
                    await gate.wait()
                    return Data([1])
                }
            }
        }
        try await waitUntil("the first fetches begun") { !begun.indexes.isEmpty }
        #expect(begun.indexes == [0, 1, 2, 3], "four at a time, the rest waiting while those four are held")
        gate.open()
        let pictures = try await finished(fetching, "the pictures fetched").get()
        #expect(begun.indexes.sorted() == [0, 1, 2, 3, 4, 5])
        #expect(pictures.count == 6)
    }

    /// A picture the HTML shows by `cid:` that is not fetched for it (past the 50th, or over 5 MB)
    /// is listed beside the message as a file, so the owner can still open it.
    @Test func cidPicturesNotFetchedAreListedAsFiles() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            id = await mail.add(account)
            let count = MessageContent.pictureLimit + 1
            let html = (0..<count).map { #"<img src="cid:p\#($0)@example.org">"# }.joined()
            var parts = (0..<count).map {
                FakeMailEngine.Part(name: "p\($0).png", type: "image/png", data: Data([1]), contentID: "<p\($0)@example.org>")
            }
            parts.append(FakeMailEngine.Part(
                name: "big.png", type: "image/png", data: Data(count: MessageContent.pictureBytes + 1),
                contentID: "<big@example.org>"))
            await mail.setBody(id, FakeMailEngine.Body(html: html + #"<img src="cid:big@example.org">"#, parts: parts))
        }
        let model = await opened(world, id)
        let content = try #require(model.items.last?.content)
        #expect(content.pictures.count == MessageContent.pictureLimit)
        #expect(Set(content.files.map(\.name)) == ["p\(MessageContent.pictureLimit).png", "big.png"])
    }

    /// The pictures of one message are fetched up to 50 MB in all: past that, the rest are listed
    /// beside it as files, however many fit the count.
    @Test func testInlinePicturesCappedInTotal() async throws {
        var id = ""
        let count = 12
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            id = await mail.add(account)
            let html = (0..<count).map { #"<img src="cid:p\#($0)@example.org">"# }.joined()
            let parts = (0..<count).map {
                FakeMailEngine.Part(
                    name: "p\($0).png", type: "image/png", data: Data(count: MessageContent.pictureBytes),
                    contentID: "<p\($0)@example.org>")
            }
            await mail.setBody(id, FakeMailEngine.Body(html: html, parts: parts))
        }
        let model = await opened(world, id)
        let content = try #require(model.items.last?.content)
        let total = content.pictures.values.reduce(0) { $0 + $1.data.count }
        #expect(total <= 50 << 20)
        #expect(!content.pictures.isEmpty)
        #expect(content.pictures.count + content.files.count == count)
    }

    /// The pictures that come after the text are shown by the web view that shows the text: the
    /// content's web view stays the same (`LockedWebViewTests` shows them coming into its page).
    @Test func testPicturesShowAfterWholeContentArrives() {
        let message = MailMessage(
            id: "m1", date: Date(timeIntervalSince1970: 1_800_000_000), from: MailAddress(email: "bo@example.org"),
            subject: "Minutes", html: #"<img src="cid:logo@example.org">"#)
        let parts = MessageContent(message)
        var whole = parts
        whole.pictures[CIDSchemeHandler.normalize("logo@example.org")] = CIDPicture(type: "image/png", data: Data([1]))
        let before = ThreadItemView.WebKey(content: parts, remote: false, dark: false, asWritten: false)
        let after = ThreadItemView.WebKey(content: whole, remote: false, dark: false, asWritten: false)
        #expect(before == after, "no new web view when the pictures come")
    }

    /// Pictures fetched for content the message no longer shows (read again meanwhile, a key came
    /// in) are not put on the content that replaced it.
    @Test func testPicturesApplyOnlyToTheContentFetchedFor() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            id = await mail.add(account)
            await mail.setBody(id, FakeMailEngine.Body(
                html: #"<img src="cid:old@example.org">"#,
                parts: [FakeMailEngine.Part(name: "old.png", type: "image/png", data: Data([1]), contentID: "<old@example.org>")]))
        }
        await world.mail.hold("mail.attachment")
        let model = ThreadModel(app: world.app, message: id)
        let opening = Task { await model.open() }
        try await world.mail.whenHeld("mail.attachment")
        await world.mail.setBody(id, FakeMailEngine.Body(
            html: #"<img src="cid:new@example.org">"#,
            parts: [FakeMailEngine.Part(name: "new.png", type: "image/png", data: Data([2]), contentID: "<new@example.org>")]))
        await model.reverify(id)
        await world.mail.release("mail.attachment")
        await opening.value
        await model.settled()
        let content = try #require(model.items.last?.content)
        #expect(Set(content.pictures.keys) == [CIDSchemeHandler.normalize("new@example.org")])
    }

    /// Reading the message again (a key came in) shows what it says now, without reopening it.
    @Test func reverifyReadsTheMessageAgain() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            id = await mail.add(account)
            await mail.setBody(id, FakeMailEngine.Body(
                protection: ["decryption": .string("not_encrypted"), "signature": .string("unknown_key")]))
        }
        let model = await opened(world, id)
        #expect(model.items.last?.content?.facts?.signature == .unknownKey)
        await world.mail.setBody(id, FakeMailEngine.Body(
            protection: ["decryption": .string("not_encrypted"), "signature": .string("valid")]))
        await model.reverify(id)
        #expect(model.items.last?.content?.facts?.signature == .valid)
    }

    /// A message unreadable once opened says so.
    @Test func anUnreadableMessageSaysSo() async throws {
        var id = ""
        let world = try await MailWorld.make { mail in
            let account = await mail.addAccount("anna@example.org")
            id = await mail.add(account)
            await mail.setBody(id, FakeMailEngine.Body(protection: ["decryption": .string("unreadable")]))
        }
        let model = await opened(world, id)
        #expect(model.items.last?.content?.isUnreadable == true)
    }
}

/// The fetches a test's picture seam was asked to begin, by part index, in order.
@MainActor private final class Begun {
    var indexes: [Int] = []
}
