// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

@testable import OutwrightUI

/// What the app posted as new-mail notices.
private final class Posted: Sendable {
    let notices = Mutex<[PlannedNotice]>([])

    var post: @Sendable ([PlannedNotice]) async -> Void {
        { planned in self.notices.withLock { $0 += planned } }
    }

    var identifiers: [String] { notices.withLock { $0.map(\.identifier) } }
}

private func notice(_ account: String, _ message: String, name: String = "Bo") -> JSONValue {
    .object([
        "account": .string(account), "message": .string(message),
        "from": .object(["name": .string(name), "email": .string("bo@example.org")]),
        "subject": .string("Hello"), "protected": .bool(false), "focused": .bool(true)
    ])
}

/// The app's own new-mail notices while its engine runs (in front, or in the background before it
/// is suspended): new Inbox mail is claimed through `mail.new_notices` and posted, so a background
/// refresh or the extension never announces it again.
@MainActor @Suite struct NewMailNoticesTests {
    @Test func newInboxMailIsClaimedAndPosted() async throws {
        let posted = Posted()
        let ids = Mutex<(account: String, inbox: String)>(("", ""))
        let world = try await MailWorld.make(prepare: { $0.postNotices = posted.post }) { mail in
            let account = await mail.addAccount("anna@example.org")
            let inbox = await mail.folder(account, .inbox)
            ids.withLock { $0 = (account, inbox) }
            await mail.setNewNotices(account, [notice(account, "m7")])
        }
        let (account, inbox) = ids.withLock { $0 }
        await world.broadcast(MailBroadcast(account: account, folder: inbox, added: ["m7"]))
        try await waitUntil { !posted.identifiers.isEmpty }
        #expect(posted.identifiers == [NoticePlan.identifierPrefix + account + ".m7"])
        #expect(posted.notices.withLock { $0.first?.title } == "Bo")
        #expect(await world.commands("mail.new_notices").map(\.params["account"]) == [account])
    }

    /// On the Mac the daemon announces new mail itself: the app claims none and posts nothing.
    @Test func onTheMacTheAppClaimsNothing() async throws {
        let posted = Posted()
        let ids = Mutex<(account: String, inbox: String)>(("", ""))
        let world = try await MailWorld.make(prepare: { $0.postNotices = posted.post; $0.capabilities = .mac }) { mail in
            let account = await mail.addAccount("anna@example.org")
            let inbox = await mail.folder(account, .inbox)
            ids.withLock { $0 = (account, inbox) }
            await mail.setNewNotices(account, [notice(account, "m7")])
        }
        let (account, inbox) = ids.withLock { $0 }
        await world.broadcast(MailBroadcast(account: account, folder: inbox, added: ["m7"], unread: 917))
        // Once the app has taken the broadcast (its unread count marks it), a claim would have begun.
        try await waitUntil("the broadcast taken") { world.app.engineFolders.first { $0.id == inbox }?.unread == 917 }
        #expect(world.app.noticeWatch == nil)
        #expect(await world.commands("push.status").isEmpty)
        #expect(await world.commands("mail.new_notices").isEmpty)
        #expect(posted.identifiers.isEmpty)
    }

    /// An account with push on is left to its pushes: its mail is not claimed by the app.
    @Test func aPushedAccountIsLeftToItsPushes() async throws {
        let posted = Posted()
        let ids = Mutex<(account: String, inbox: String)>(("", ""))
        let world = try await MailWorld.make(prepare: { $0.postNotices = posted.post }) { mail in
            let account = await mail.addAccount("anna@example.org")
            let inbox = await mail.folder(account, .inbox)
            ids.withLock { $0 = (account, inbox) }
            await mail.setPush(account, enabled: true)
            await mail.setNewNotices(account, [notice(account, "m7")])
        }
        let (account, inbox) = ids.withLock { $0 }
        await world.broadcast(MailBroadcast(account: account, folder: inbox, added: ["m7"]))
        // The claim the broadcast started has ended: it would have asked and posted by then.
        try await waitUntil { world.app.noticeWatch != nil }
        await world.app.noticeWatch?.value
        #expect(await !world.commands("push.status").isEmpty)
        #expect(await world.commands("mail.new_notices").isEmpty)
        #expect(posted.identifiers.isEmpty)
    }

    /// Mail added to another folder than an Inbox is never new mail to announce.
    @Test func mailInAnotherFolderIsNotAnnounced() async throws {
        let posted = Posted()
        let ids = Mutex<(account: String, archive: String)>(("", ""))
        let world = try await MailWorld.make(prepare: { $0.postNotices = posted.post }) { mail in
            let account = await mail.addAccount("anna@example.org")
            let archive = await mail.folder(account, .archive)
            ids.withLock { $0 = (account, archive) }
            await mail.setNewNotices(account, [notice(account, "m7")])
        }
        let (account, archive) = ids.withLock { $0 }
        await world.broadcast(MailBroadcast(account: account, folder: archive, added: ["m7"], unread: 3))
        // The broadcast was handled: its count is the folder's, set just before a claim would start.
        try await waitUntil { world.app.engineFolders.first { $0.id == archive }?.unread == 3 }
        #expect(world.app.engineFolders.first { $0.id == archive }?.unread == 3)
        #expect(world.app.noticeWatch == nil, "no claim was started")
        #expect(await world.commands("mail.new_notices").isEmpty)
    }

    /// Under the bell's Do Not Disturb the new mail is claimed all the same and nothing is posted
    /// (main's announceNewMail): it is not announced later either.
    @Test func underDoNotDisturbNothingIsPosted() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let notices = [MailNotice(account: "a1", message: "m1", from: MailAddress(email: "bo@example.org"),
            subject: "Hej", isProtected: false, isFocused: true)]
        let batches = [AccountNotices(account: "a1", name: "Anna", notices: notices)]
        #expect(AppModel.plannedNotices(batches, doNotDisturb: .untilOneHour(from: start), at: start).isEmpty)
        #expect(AppModel.plannedNotices(batches, doNotDisturb: DoNotDisturb(), at: start).count == 1)
        #expect(AppModel.plannedNotices(batches, doNotDisturb: .untilOneHour(from: start), at: start.addingTimeInterval(3_700)).count == 1)
    }

    /// Past ten the rest are one summary, which opens the Inbox; a protected message's subject never
    /// reaches the lock screen.
    @Test func manyNewMessagesEndInASummary() {
        let notices = (1...12).map { number in
            MailNotice(account: "a1", message: "m\(number)", from: MailAddress(email: "bo@example.org"),
                subject: "Subject \(number)", isProtected: number == 12, isFocused: true)
        }
        let planned = AppModel.plannedNotices([AccountNotices(account: "a1", name: "Anna", notices: notices)])
        #expect(planned.count == NoticePlan.limit + 1)
        #expect(planned.first?.message == nil)
        #expect(planned.last?.message == "m12")
        #expect(planned.last?.body.contains("Subject 12") == false)
    }

    /// A tapped notice opens what it named: its message, or for the summary its account's Inbox.
    @Test func aTappedNoticeOpensWhatItNamed() {
        let notices = (1...11).map { number in
            MailNotice(account: "a1", message: "m\(number)", from: MailAddress(email: "bo@example.org"),
                subject: "Subject", isProtected: false, isFocused: true)
        }
        let planned = AppModel.plannedNotices([AccountNotices(account: "a1", name: "Anna", notices: notices)])
        let requests = planned.map { MessageRequest(userInfo: NoticePlan.userInfo(account: $0.account, message: $0.message)) }
        // What each opens: the summary its account's Inbox, the last notice its message.
        #expect(requests.first??.message == nil)
        #expect(requests.first??.account == "a1")
        #expect(requests.last??.message == "m11")
        #expect(requests.last??.account == "a1")
    }
}
