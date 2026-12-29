// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import SwiftUI
import Testing
import UserNotifications

@testable import OutwrightUI

private final class Posted: Sendable {
    let notices = Mutex<[PlannedNotice]>([])

    var post: @Sendable ([PlannedNotice]) async -> Void {
        { planned in self.notices.withLock { $0 += planned } }
    }

    var identifiers: [String] { notices.withLock { $0.map(\.identifier) } }
}

private actor Badges {
    var shown: [Int] = []
    func add(_ count: Int) { shown.append(count) }
}

private func notice(_ account: String, _ message: String, name: String = "Bo") -> JSONValue {
    .object([
        "account": .string(account), "message": .string(message),
        "from": .object(["name": .string(name), "email": .string("bo@example.org")]),
        "subject": .string("Hello"), "protected": .bool(false), "focused": .bool(true)
    ])
}

private struct RefusingCenter: NoticeCenter {
    func add(_ request: UNNotificationRequest, done: @escaping @Sendable ((any Error)?) -> Void) {
        done(NSError(domain: "UNErrorDomain", code: 1))
    }

    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
    func delivered() async -> [DeliveredNotice] { [] }
}

@MainActor private final class FakeEditor: UnsavedWork {
    var hasChanges: Bool
    let saves: Bool
    private(set) var saved = 0

    init(hasChanges: Bool, saves: Bool = true) {
        self.hasChanges = hasChanges
        self.saves = saves
    }

    func saveForQuit() async -> Bool {
        saved += 1
        return saves
    }
}

@MainActor private func lockDefaults(on: Bool) -> UserDefaults {
    let defaults = freshDefaults()
    defaults.set(on, forKey: SettingsKeys.appLock)
    return defaults
}

@MainActor private final class Flag {
    private(set) var isSet = false
    func set() { isSet = true }
}

/// What the app tells the owner and asks of the owner while it runs: the badge, new mail notices,
/// what needs attention (read when the engine says so, never on a timer), what is working, the
/// lock, undoing a send, and what is saved or asked when the app quits.
@MainActor @Suite struct AppNoticesScenarioTests {
    @Test(.scenario) func newMailAndTheBadge() async throws {
        let posted = Posted()
        let badges = Badges()
        var made = ("", "", "")
        let world = try await MailWorld.make(prepare: { $0.postNotices = posted.post }) { mail in
            let account = await mail.addAccount("anna@example.org")
            await mail.add(account)
            await mail.add(account)
            await mail.add(account, unread: false)
            await mail.add(account, .archive)
            made = (account, await mail.folder(account, .inbox), await mail.folder(account, .archive))
            await mail.setNewNotices(account, [notice(account, "m7")])
        }
        defer { world.close() }
        let (account, inbox, archive) = made
        let app = world.app
        app.setBadge = { await badges.add($0) }

        try await step("the badge is the unread Inbox count, told to the engine with Focused, and none is counted before it is shown") {
            app.countBadge()
            await app.badgeWatch?.value
            #expect(await badges.shown.isEmpty)
            #expect(await world.commands("mail.unread_count").isEmpty)
            let defaults = freshDefaults()
            defaults.set(false, forKey: SettingsKeys.focusedInbox)
            app.showBadge(defaults: defaults)
            try await world.until("the badge counted") { await badges.shown == [2] }
            let focused = await world.engine.settingsRequests.last { $0["key"]?.string == "focused" }
            #expect(focused?["value"]?.bool == false)
        }
        try await step("new Inbox mail is claimed once and posted, mail in another folder is not announced") {
            await world.broadcast(MailBroadcast(account: account, folder: archive, added: ["m8"], unread: 3))
            try await waitUntil("the archive broadcast taken") { app.engineFolders.first { $0.id == archive }?.unread == 3 }
            #expect(app.noticeWatch == nil && posted.identifiers.isEmpty)
            #expect(await world.commands("mail.new_notices").isEmpty)
            await world.broadcast(MailBroadcast(account: account, folder: inbox, added: ["m7"]))
            try await waitUntil("posted") { !posted.identifiers.isEmpty }
            #expect(posted.identifiers == [NoticePlan.identifierPrefix + account + ".m7"])
            #expect(posted.notices.withLock { $0.first?.title } == "Bo")
            #expect(await world.commands("mail.new_notices").map(\.params["account"]) == [account])
        }
        try await step("an account that is pushed is left to its pushes, and the Mac's app claims nothing") {
            await world.mail.setPush(account, enabled: true)
            await world.mail.setNewNotices(account, [notice(account, "m9")])
            let claims = await world.commands("mail.new_notices").count
            let before = posted.identifiers.count
            await world.broadcast(MailBroadcast(account: account, folder: inbox, added: ["m9"]))
            try await waitUntil("a claim began") { app.noticeWatch != nil }
            await app.noticeWatch?.value
            #expect(await !world.commands("push.status").isEmpty)
            #expect(await world.commands("mail.new_notices").count == claims)
            #expect(posted.identifiers.count == before)
            let mac = try await MailWorld.make(prepare: { $0.postNotices = posted.post; $0.capabilities = .mac }) { mail in
                let id = await mail.addAccount("mac@example.org")
                await mail.setNewNotices(id, [notice(id, "m1")])
            }
            defer { mac.close() }
            let macAccount = try #require(mac.app.engineAccounts.first?.id)
            let macInbox = await mac.mail.folder(macAccount, .inbox)
            await mac.broadcast(MailBroadcast(account: macAccount, folder: macInbox, added: ["m1"], unread: 917))
            try await waitUntil("taken") { mac.app.engineFolders.first { $0.id == macInbox }?.unread == 917 }
            #expect(mac.app.noticeWatch == nil && posted.identifiers.count == before)
            #expect(await mac.commands("mail.new_notices").isEmpty)
            #expect(await mac.commands("push.status").isEmpty)
        }
        try await step("a plan is empty under Do Not Disturb, ends many messages in a summary, and a tap opens what it named") {
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            let one = [MailNotice(account: "a1", message: "m1", from: MailAddress(email: "bo@example.org"),
                subject: "Hej", isProtected: false, isFocused: true)]
            let batches = [AccountNotices(account: "a1", name: "Anna", notices: one)]
            #expect(AppModel.plannedNotices(batches, doNotDisturb: .untilOneHour(from: start), at: start).isEmpty)
            #expect(AppModel.plannedNotices(batches, doNotDisturb: DoNotDisturb(), at: start).count == 1)
            #expect(AppModel.plannedNotices(batches, doNotDisturb: .untilOneHour(from: start), at: start.addingTimeInterval(3_700)).count == 1)
            let many = (1...12).map { number in
                MailNotice(account: "a1", message: "m\(number)", from: MailAddress(email: "bo@example.org"),
                    subject: "Subject \(number)", isProtected: number == 12, isFocused: true)
            }
            let planned = AppModel.plannedNotices([AccountNotices(account: "a1", name: "Anna", notices: many)])
            #expect(planned.count == NoticePlan.limit + 1 && planned.first?.message == nil)
            #expect(planned.last?.message == "m12" && planned.last?.body.contains("Subject 12") == false)
            let requests = planned.map { MessageRequest(userInfo: NoticePlan.userInfo(account: $0.account, message: $0.message)) }
            #expect(requests.first??.message == nil && requests.first??.account == "a1")
            #expect(requests.last??.message == "m12" && requests.last??.account == "a1")
        }
        try await step("a notice the system refuses is noted, and a tap opens its message or its account's Inbox") {
            let folder = PhoneLogFolder()
            defer { folder.remove() }
            let planned = (1...2).map { PlannedNotice(identifier: "n\($0)", title: "Bo", body: "Hello", account: "a1", message: "m\($0)") }
            await NewMailPosting.post(planned, center: RefusingCenter(), log: folder.log)
            #expect(folder.entries().map { $0?.cause } == ["UNErrorDomain 1", "UNErrorDomain 1"])

            app.selectedTab = .calendar
            app.isDrawerOpen = true
            app.showMessage(MessageRequest(message: nil, account: account.uppercased()))
            #expect(app.selectedTab == .mail && !app.isDrawerOpen && app.messageWindows.isEmpty)
            #expect(app.scope == .folder(inbox))
            app.showMessage(MessageRequest(message: nil, account: "nobody"))
            #expect(app.scope == .folder(inbox))
            #expect(MessageRequest(userInfo: ["message": Int64(7)]) == nil && MessageRequest(userInfo: ["message": 7]) == nil)
            #expect(MessageRequest(userInfo: ["message": "x"]) == nil && MessageRequest(userInfo: ["message": Int64(-3)]) == nil)
            #expect(MessageRequest(userInfo: [:]) == nil)
            let old = MessageRequest(userInfo: ["account": account, "message": Int64(42)])
            #expect(old?.message == nil && old?.account == account.lowercased())
            let named = MessageRequest(userInfo: ["account": account, "message": "m42", "s": "sub-1", "aps": ["alert": ["loc-key": "push.newMail"]]])
            #expect(named?.message == "m42" && named?.account == account)
            #expect(MessageRequest(userInfo: ["account": account])?.message == nil)
        }
        try await step("the Mac's badge is counted when the daemon is reached after a failed start and again after a restart") {
            func daemon(unread: Int) -> ScriptedEngine {
                ScriptedEngine { request, _ in
                    request.command == "mail.unread_count"
                        ? [ScriptedEngine.result(.object(["unread": .number(Double(unread))]))] : [ScriptedEngine.result()]
                }
            }
            @MainActor func mac(_ first: ScriptedEngine, host: FakeEngineHost, badges: Badges) -> AppModel {
                let model = AppModel(client: AppModel.engineClient(first, name: "outwright-mac"), host: host)
                model.capabilities = .mac
                model.reconnectDelays = [.milliseconds(1)]
                model.setBadge = { await badges.add($0) }
                return model
            }
            let gone = ScriptedEngine()
            await gone.close()
            let late = Badges()
            let afterFailure = mac(gone, host: FakeEngineHost(connections: [daemon(unread: 4)]), badges: late)
            await afterFailure.startEngine()
            afterFailure.showBadge(defaults: freshDefaults())
            try await waitUntilAsync("the badge counted") { await !late.shown.isEmpty }
            #expect(await late.shown.last == 4)

            let first = daemon(unread: 2)
            let again = Badges()
            let restarted = mac(first, host: FakeEngineHost(connections: [daemon(unread: 5)]), badges: again)
            await restarted.startEngine()
            restarted.showBadge(defaults: freshDefaults())
            try await waitUntilAsync("the first daemon's badge") { await again.shown == [2] }
            await first.close()
            await restarted.refresh()
            try await waitUntilAsync("the restarted daemon's badge") { await again.shown.count >= 2 }
            #expect(await again.shown == [2, 5])
        }
    }

    @Test(.scenario) func whatNeedsAttentionIsReadWhenTheEngineSays() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.note(id, area: "send", code: "smtp.rejected.554", failure: "refused") }
        }
        defer { world.close() }
        let id = anna
        func reads() async -> Int { await world.commands("accounts.list").count }

        try await step("no timer and no sync's end reads attention, only the engine's broadcast does") {
            try await world.until { await MainActor.run { !world.app.attention(for: id).isEmpty } }
            #expect(world.app.attention(for: id).map(\.id) == [AttentionItem.id(for: .notSent)])
            await world.app.settleAttention()
            let before = await reads()
            let details = await world.commands("accounts.get").count
            for state in ["syncing", "synced"] {
                await world.engine.broadcast("sync", .object(["account": .string(id), "state": .string(state), "pending": .number(0)]))
            }
            try await waitUntil("the sync's end taken") { world.app.engineAccounts.first?.sync.state == .synced }
            try await runLoopTurned()
            await world.app.settleAttention()
            #expect(await reads() == before)
            #expect(await world.commands("accounts.get").count == details)
            #expect(await world.commands("diagnostics.journal").isEmpty)
            #expect(await world.commands("mail.pending").isEmpty)
        }
        try await step("the attention broadcast looks again, a burst is one look in flight and one waiting, and lost broadcasts look again") {
            await world.mail.changeAccounts { $0.note(id, area: "send") }
            let before = await reads()
            await world.engine.broadcast("attention", .object(["account": .string(id)]))
            try await world.until { await MainActor.run { world.app.attention(for: id).isEmpty } }
            await world.app.settleAttention()
            #expect(await reads() == before + 1)
            let attention = try JSONDecoder().decode(EngineEvent.self, from: Data(
                #"{"protocol":1,"type":"attention","payload":{"account":"\#(id)"}}"#.utf8))
            await world.mail.hold("accounts.list")
            let burst = await reads()
            world.app.engineBroadcast(attention)
            try await world.mail.whenHeld("accounts.list")
            for _ in 0..<4 { world.app.engineBroadcast(attention) }
            await world.mail.release("accounts.list")
            await world.app.settleAttention()
            #expect(await reads() - burst <= 2)
            await world.mail.changeAccounts { $0.note(id, area: "send", code: "smtp.rejected.554", failure: "refused") }
            world.app.engineBroadcast(.overflowed)
            await world.app.settleAttention()
            #expect(!world.app.attention(for: id).isEmpty, "lost broadcasts look again")
        }
        try await step("an older daemon's failures still show from its journal, and a daemon that lists attention is taken at its word") {
            let old = try await MailWorld.make { mail in
                let account = await mail.addAccount("old@example.org")
                await mail.changeAccounts {
                    $0.listsAttention = false
                    $0.note(account, area: "send", code: "smtp.rejected.554", failure: "refused")
                }
            }
            defer { old.close() }
            await old.app.settleAttention()
            let oldID = try #require(old.app.engineAccounts.first?.id)
            #expect(old.app.attention(for: oldID).map(\.id) == [AttentionItem.id(for: .notSent)])
            #expect(await !old.commands("diagnostics.journal").isEmpty)
            let current = try await MailWorld.make { mail in
                let account = await mail.addAccount("new@example.org")
                await mail.changeAccounts { $0.note(account, area: "mail", code: "imap.net") }
            }
            defer { current.close() }
            await current.app.settleAttention()
            let currentID = try #require(current.app.engineAccounts.first?.id)
            #expect(!current.app.attention(for: currentID).isEmpty)
            #expect(await current.commands("diagnostics.journal").isEmpty)
        }
    }

    @Test(.scenario) func workShownAfterAWhileAndTheLockAndTheQuit() async throws {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let checking = WorkSummary([AccountActivity(account: "a1", work: [EngineWork(kind: .sync)])])
        let waiting = WorkSummary([AccountActivity(account: "a1", work: [EngineWork(kind: .sync, waiting: .network)])])
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

        try await step("short work never shows, work that lasts shows and follows the work, and stays briefly after it ends") {
            var timing = WorkStatusTiming()
            let due = timing.update(checking, at: at(0))
            #expect(timing.shown == nil && due == at(WorkStatusTiming.showAfter))
            _ = timing.update(nil, at: at(0.5))
            _ = timing.tick(at: at(5))
            #expect(timing.shown == nil)
            _ = timing.update(checking, at: at(10))
            #expect(timing.tick(at: at(10 + WorkStatusTiming.showAfter)) == nil && timing.shown == checking)
            _ = timing.update(waiting, at: at(12))
            #expect(timing.shown == waiting)
            let end = timing.update(nil, at: at(13))
            #expect(timing.shown == waiting && end == at(13 + WorkStatusTiming.keepFor))
            #expect(timing.tick(at: at(13 + WorkStatusTiming.keepFor)) == nil && timing.shown == nil)
        }
        try await step("short gaps join the work, and work after a rest waits again") {
            var timing = WorkStatusTiming()
            _ = timing.update(checking, at: at(0))
            _ = timing.update(nil, at: at(0.6))
            _ = timing.update(checking, at: at(0.8))
            _ = timing.tick(at: at(WorkStatusTiming.showAfter))
            #expect(timing.shown == checking)
            _ = timing.update(nil, at: at(2))
            _ = timing.update(waiting, at: at(2.2))
            _ = timing.tick(at: at(2 + WorkStatusTiming.keepFor))
            #expect(timing.shown == waiting)
            _ = timing.update(nil, at: at(20))
            _ = timing.tick(at: at(30))
            _ = timing.update(checking, at: at(30))
            #expect(timing.shown == nil)
            _ = timing.tick(at: at(30 + WorkStatusTiming.showAfter))
            #expect(timing.shown == checking)
        }
        try await step("a wait too short to show never shows, a longer one shows after the delay, and shows at least the minimum") {
            let delay = Duration.milliseconds(250)
            let minimum = Duration.milliseconds(400)
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let flag = DelayedFlag(delay: delay, minimum: minimum, sleep: sleeps.sleep)
            flag.set(true)
            try await waitUntil("the delay begun") { sleeps.count(delay) == 1 }
            let delaying = flag.timer
            flag.set(false)
            sleeps.end(delay)
            await delaying?.value
            #expect(!flag.isShown)
            flag.set(true)
            try await waitUntil("the delay begun again") { sleeps.count(delay) == 1 }
            #expect(!flag.isShown)
            sleeps.end(delay)
            await flag.timer?.value
            #expect(flag.isShown)
            flag.set(false)
            #expect(flag.isShown, "the wait ended before the minimum")
            try await waitUntil("the minimum begun") { sleeps.count(minimum) == 1 }
            sleeps.end(minimum)
            await flag.timer?.value
            #expect(!flag.isShown)
            flag.set(true)
            try await waitUntil("the delay begun a third time") { sleeps.count(delay) == 1 }
            sleeps.end(delay)
            await flag.timer?.value
            flag.set(false)
            flag.set(true)
            try await waitUntil("the minimum begun again") { sleeps.count(minimum) == 1 }
            sleeps.end(minimum)
            await flag.timer?.value
            #expect(flag.isShown, "still waiting")
            flag.set(false)
            #expect(!flag.isShown)
        }
        try await step("the lock is off, covers while inactive, locks in the background and asks on return, once at a time") {
            let off = QueuedUnlock([.unlocked])
            let never = AppLock(unlock: off, defaults: lockDefaults(on: false))
            for phase in [ScenePhase.inactive, .background, .active] {
                never.sceneChanged(to: phase)
                #expect(!never.isLocked && !never.isCovered)
            }
            #expect(off.asks == 0)
            let cold = AppLock(unlock: QueuedUnlock([.unlocked], held: true), defaults: lockDefaults(on: true))
            #expect(cold.isLocked && cold.isCovered)

            let unlock = QueuedUnlock([.unlocked], held: true)
            let lock = AppLock(unlock: unlock, defaults: lockDefaults(on: true))
            lock.sceneChanged(to: .active)
            try await waitUntil("asked") { unlock.asks == 1 }
            unlock.release()
            try await waitUntil("unlocked") { !lock.isLocked }
            lock.sceneChanged(to: .inactive)
            #expect(lock.isCovered && !lock.isLocked)
            lock.sceneChanged(to: .active)
            #expect(!lock.isCovered && unlock.asks == 1)
            lock.sceneChanged(to: .background)
            #expect(lock.isLocked)
        }
        try await step("the system's sheet does not ask again, a refused unlock keeps the cover, and an answer after leaving does not unlock") {
            let unlock = QueuedUnlock([.refused, .unlocked, .unlocked], held: true)
            let lock = AppLock(unlock: unlock, defaults: freshDefaults())
            lock.setOn(true)
            lock.sceneChanged(to: .active)
            lock.sceneChanged(to: .background)
            lock.sceneChanged(to: .active)
            lock.sceneChanged(to: .active)
            try await waitUntil("asked once") { unlock.asks == 1 }
            lock.sceneChanged(to: .inactive)
            lock.sceneChanged(to: .active)
            #expect(lock.isLocked && unlock.asks == 1)
            unlock.release()
            try await waitUntil("refused") { lock.lastAttemptFailed }
            #expect(lock.isLocked && lock.isCovered)
            await lock.unlock()
            #expect(!lock.isLocked && !lock.lastAttemptFailed && unlock.asks == 2)

            let leaving = QueuedUnlock([.unlocked], held: true)
            let left = AppLock(unlock: leaving, defaults: freshDefaults())
            left.setOn(true)
            left.sceneChanged(to: .background)
            left.sceneChanged(to: .active)
            try await waitUntil("asked") { leaving.asks == 1 }
            left.sceneChanged(to: .background)
            leaving.release()
            try await waitUntil("answered") { leaving.ended == 1 }
            #expect(left.isLocked)
            let failed = QueuedUnlock([.failed])
            let broken = AppLock(unlock: failed, defaults: freshDefaults())
            broken.setOn(true)
            broken.sceneChanged(to: .background)
            broken.sceneChanged(to: .active)
            try await waitUntil("failed") { broken.lastAttemptFailed }
            #expect(broken.isLocked && broken.isCovered)
            let stored = lockDefaults(on: true)
            let turning = AppLock(unlock: QueuedUnlock([.refused]), defaults: stored)
            turning.setOn(false)
            #expect(!turning.isLocked && !turning.isCovered && !turning.isOn && !stored.bool(forKey: SettingsKeys.appLock))
            turning.sceneChanged(to: .active)
            turning.setOn(true)
            #expect(turning.isOn && !turning.isLocked)
            turning.sceneChanged(to: .background)
            #expect(turning.isLocked)
        }
        try await step("quitting asks only about editors with changes, honours cancel, save and don't save, and waits for settings saved on closing") {
            let app = AppModel()
            let contact = ContactEditorModel(app: app, editing: nil, prefill: nil)
            let event = EventEditorModel(app: app, editing: nil, day: Date(timeIntervalSince1970: 1_800_000_000))
            app.editorOpened(contact)
            app.editorOpened(event)
            #expect(app.unsavedEditors.isEmpty)
            contact.details.note = "typed"
            event.details.title = "Planning"
            #expect(app.unsavedEditors.count == 2)
            app.editorClosed(contact)
            #expect(app.unsavedEditors.count == 1)

            let quit = AppModel()
            let dirty = FakeEditor(hasChanges: true)
            let clean = FakeEditor(hasChanges: false)
            quit.editorOpened(dirty)
            quit.editorOpened(clean)
            quit.closeSheetsForQuit()
            #expect(await quit.resolveUnsaved(.cancel) == false && !quit.usage.view.quitting && dirty.saved == 0)
            #expect(await quit.resolveUnsaved(.save) == true && dirty.saved == 1 && clean.saved == 0)
            let discarding = AppModel()
            let ignored = FakeEditor(hasChanges: true)
            discarding.editorOpened(ignored)
            #expect(await discarding.resolveUnsaved(.discard) == true && ignored.saved == 0)
            let failing = AppModel()
            let stays = FakeEditor(hasChanges: true, saves: false)
            failing.editorOpened(stays)
            #expect(await failing.resolveUnsaved(.save) == false && !failing.usage.view.quitting && stays.saved == 1)

            let saving = AppModel()
            let done = Flag()
            let gate = TestGate()
            defer { gate.open() }
            saving.keepUntilQuit(Task {
                await gate.wait()
                done.set()
            })
            let quitting = Task { await saving.prepareToQuit() }
            try await waitUntil("the quit waiting for the save") { saving.closingSaves.isEmpty }
            gate.open()
            _ = await quitting.value
            #expect(done.isSet)
        }
    }

    @Test(.scenario) func undoingASendAndWhatIsSavedOnLeaving() async throws {
        var made = ""
        let world = try await MailWorld.make { mail in
            made = await mail.addAccount("anna@example.org")
            let id = made
            await mail.changeAccounts { $0.change(id) { $0.cardDAV = "https://dav.example.org/card/" } }
        }
        defer { world.close() }
        let account = made
        let app = world.app
        await app.reloadAccountDetails()
        let gate = TestGate()
        defer { gate.open() }
        app.sendHoldWait = { _ in await gate.wait() }
        func held(_ pending: String = "p1", draft: String = "m1") -> HeldSend {
            HeldSend(pending: pending, draft: draft, account: account, hold: .seconds(10))
        }

        try await step("a send without a hold offers no undo, and one with a hold shows it until the hold ends, then refreshes") {
            await app.sent(from: account)
            #expect(app.sending == nil)
            #expect(await world.commands("mail.pending_discard").isEmpty)
            let unheld = await world.commands("sync.refresh").count
            let sent = Task { await app.sent(from: account, held: held()) }
            try await world.until("Undo shown") { app.sending?.canUndo == true }
            #expect(await world.commands("sync.refresh").count == unheld)
            gate.open()
            try await finished(sent).get()
            #expect(app.sending == nil)
            #expect(await world.commands("sync.refresh").last?.params == ["area": "mail", "account": account])
        }
        try await step("undo discards and reopens the draft, too late opens nothing, a failure brings the toast back") {
            let reopened = TestGate()
            app.sendHoldWait = { _ in await reopened.wait() }
            defer { reopened.open() }
            let sent = Task { await app.sent(from: account, held: held()) }
            try await world.until("Undo shown") { app.sending?.canUndo == true }
            await app.undoSend()
            #expect(await world.commands("mail.pending_discard").map(\.params) == [["id": "p1"]])
            #expect(app.composeRequest?.kind == .draft("m1") && app.sending == nil)
            app.composeRequest = nil
            let refreshes = await world.commands("sync.refresh").count
            reopened.open()
            try await finished(sent).get()
            #expect(await world.commands("sync.refresh").count == refreshes)
            #expect(app.sending == nil)

            let late = TestGate()
            app.sendHoldWait = { _ in await late.wait() }
            defer { late.open() }
            await world.mail.setDiscardFailure("not_found")
            let tooLate = Task { await app.sent(from: account, held: held("p2", draft: "m2")) }
            try await world.until("Undo shown") { app.sending?.canUndo == true }
            await app.undoSend()
            #expect(app.composeRequest == nil && app.sending == nil)
            late.open()
            try await finished(tooLate).get()

            let failing = TestGate()
            app.sendHoldWait = { _ in await failing.wait() }
            defer { failing.open() }
            await world.mail.setDiscardFailure("server_failed")
            let failed = Task { await app.sent(from: account, held: held("p3", draft: "m3")) }
            try await world.until("Undo shown") { app.sending?.canUndo == true }
            await app.undoSend()
            #expect(app.sending?.canUndo == true && app.composeRequest == nil)
            failing.open()
            try await finished(failed).get()
            await world.mail.setDiscardFailure(nil)
        }
        try await step("a second send keeps the first held, and going to the background releases what is held") {
            let two = TestGate()
            app.sendHoldWait = { _ in await two.wait() }
            defer { two.open() }
            let discards = await world.commands("mail.pending_discard").count
            let first = Task { await app.sent(from: account, held: held("p4", draft: "m4")) }
            try await waitUntil("the first hold under way") { two.arrived == 1 }
            let second = Task { await app.sent(from: account, held: held("p5", draft: "m5")) }
            try await waitUntil("the second hold under way") { two.arrived == 2 }
            await app.undoSend()
            #expect(await world.commands("mail.pending_discard").map(\.params).last == ["id": "p5"])
            #expect(await world.commands("mail.pending_discard").count == discards + 1)
            #expect(app.composeRequest?.kind == .draft("m5"))
            await app.sceneChanged(toActive: false, grace: .seconds(60)).value
            #expect(await world.commands("mail.pending_release").count == 1)
            #expect(app.sending == nil)
            two.open()
            try await finished(first).get()
            try await finished(second).get()
            await app.sceneChanged(toActive: true).value
        }
        try await step("the hold is ten seconds unless the owner chose a listed delay or turned it off") {
            let defaults = freshDefaults()
            #expect(UndoSend.hold(defaults) == 10)
            defaults.set(30, forKey: SettingsKeys.undoSendDelay)
            #expect(UndoSend.hold(defaults) == 30)
            defaults.set(7, forKey: SettingsKeys.undoSendDelay)
            #expect(UndoSend.hold(defaults) == 10)
            defaults.set(false, forKey: SettingsKeys.undoSend)
            #expect(UndoSend.hold(defaults) == 0)
        }
        try await step("a signature, names, a server address or a subscription the engine refuses on leaving is told, and one saved is not") {
            @MainActor func saved() async { for save in app.closingSaves { await save.value } }
            await world.mail.changeAccounts {
                $0.settings["signature.\(account)"] = .string("A")
                $0.refusedSettings["signature.\(account)"] = "server_failed"
            }
            let draft = SignatureDraft(app: app)
            draft.account = account
            await draft.load()
            #expect(draft.read == "A")
            draft.text = "Anna"
            draft.save(account)
            await saved()
            #expect(app.settings.notSaved)
            await world.mail.changeAccounts { $0.refusedSettings["signature.\(account)"] = nil }
            draft.save(account)
            await saved()
            #expect(await world.mail.changeAccounts { $0.settings["signature.\(account)"] } == .string("Anna"))
            #expect(draft.read == "Anna")

            app.settings.keepNames(account, AccountNames(name: "Work"))
            await saved()
            #expect(app.engineAccounts.first?.name == "Work")
            await world.mail.fail("accounts.set")
            app.settings.keepNames(account, AccountNames(name: "Other"))
            await saved()
            #expect(app.settings.notSaved)
            let model = ServerSettingsModel(app: app, account: try #require(app.engineAccounts.first { $0.id == account }))
            model.cardDAV = "https://dav.example.org/other/"
            await model.keepOnLeaving()
            #expect(app.settings.notSaved)
            await world.mail.succeed("accounts.set")
            await world.mail.fail("subscriptions.update")
            let calendar = CalendarRow(id: "cal-1", name: "Holidays", subscribed: true)
            app.settings.keepSubscription(calendar, name: "Days off", color: calendar.colorValue)
            await saved()
            #expect(app.settings.notSaved)
        }
    }
}
