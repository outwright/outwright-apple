// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing
import UserNotifications

@testable import OutwrightClient

/// What the notification extension handed iOS.
private final class Handed: @unchecked Sendable {
    private let lock = NSLock()
    private var contents: [UNNotificationContent] = []

    func hand(_ content: UNNotificationContent) { lock.withLock { contents.append(content) } }
    var all: [UNNotificationContent] { lock.withLock { contents } }

    /// Waits for a first content.
    func first(fileID: String = #fileID, line: Int = #line) async throws -> UNNotificationContent? {
        try await waitUntilAsync("a content handed iOS", fileID: fileID, line: line) { !self.all.isEmpty }
        return all.first
    }
}

/// A push as it came: a subscription id and the generic words.
private func push(_ info: [AnyHashable: Any] = ["s": "sub-1"]) -> UNNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = "Outwright"
    content.body = "New mail"
    content.userInfo = info
    content.sound = .default
    return content
}

/// The app's requests for the home, asked by the test: every watch not ended hears each ask.
private final class AskedHome: HomeRequests {
    private let watchers = Mutex<[Int: @Sendable () -> Void]>([:])
    private let next = Mutex(0)
    /// The home is asked for the moment a watch begins: the app's ask landing as the push starts.
    private let asksAsItWatches: Bool

    init(asksAsItWatches: Bool = false) {
        self.asksAsItWatches = asksAsItWatches
    }

    /// Whether the app wants the home (what the extension's check finds).
    let wanted = Mutex(false)
    /// How often the extension told the home released.
    let releases = Mutex(0)

    var watching: Int { watchers.withLock { $0.count } }

    /// The app asks for the home.
    func ask() {
        for asked in watchers.withLock({ Array($0.values) }) { asked() }
    }

    func want() { ask() }
    func letGo() {}
    func isWanted() -> Bool { wanted.withLock { $0 } }
    func released() { releases.withLock { $0 += 1 } }
    func watchReleased(_ done: @escaping @Sendable () -> Void) -> any HomeRequestWatch { Watch {} }

    func watch(_ asked: @escaping @Sendable () -> Void) -> any HomeRequestWatch {
        let key = next.withLock { next in
            next += 1
            return next
        }
        watchers.withLock { $0[key] = asked }
        if asksAsItWatches { asked() }
        return Watch { self.watchers.withLock { _ = $0.removeValue(forKey: key) } }
    }

    private struct Watch: HomeRequestWatch {
        let ending: @Sendable () -> Void
        func end() { ending() }
    }
}

/// How often the one-shot engine was opened and closed, and what each opening answers.
private final class Openings: Sendable {
    let opened = Mutex(0)
    let closed = Mutex(0)
    let answers: Mutex<[Answer]>
    /// What closing the engine waits at, when it hangs.
    let closing: TestGate?

    enum Answer: Sendable { case held, failed, engine(ScriptedEngine) }

    /// `answers` in turn; the last answers every opening after it.
    init(_ answers: [Answer], closing: TestGate? = nil) {
        self.answers = Mutex(answers)
        self.closing = closing
    }

    func open() async -> EngineOpening {
        opened.withLock { $0 += 1 }
        let answer = answers.withLock { list in list.count > 1 ? list.removeFirst() : list.first }
        switch answer {
        case .held?: return .held
        case .failed?, nil: return .failed(cause: "noHome")
        case let .engine(engine)?:
            return .opened(engine) {
                await self.closing?.wait()
                self.closed.withLock { $0 += 1 }
            }
        }
    }
}

/// Notification Centre holding `shown`, and the notices removed from it; with `holding`, reading
/// what it holds waits at `hold` until the test opens it.
private final class DeliveredCenter: NoticeCenter {
    let shown: [DeliveredNotice]
    let removed = Mutex<[String]>([])
    let hold = TestGate()

    init(_ shown: [DeliveredNotice] = [], holding: Bool = false) {
        self.shown = shown
        if !holding { hold.open() }
    }

    func add(_ request: UNNotificationRequest, done: @escaping @Sendable ((any Error)?) -> Void) { done(nil) }
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) { removed.withLock { $0 += identifiers } }
    func delivered() async -> [DeliveredNotice] {
        await hold.wait()
        return shown
    }
}

private let payload = Data(#"{"s":"sub-1"}"#.utf8)
private let words = PushWords(
    protectedBody: "Encrypted message", nothingNew: PushNoticeText(title: "Updated", body: "Nothing new")
) { "\($0) new messages" }
private let hour = Duration.seconds(3600)

private func notice(_ number: Int, name: String = "Bo") -> JSONValue {
    .object([
        "account": .string("a1"), "message": .string("m\(number)"),
        "from": .object(["name": .string(name), "email": .string("bo@example.org")]),
        "subject": .string("Subject \(number)"), "protected": .bool(false), "focused": .bool(true)
    ])
}

/// An engine whose push brought `notices` (why `found`, or `nothingNew` for none), whose Inbox
/// badge counts `unread`, and whose one account is Anna's.
private func pushedEngine(_ notices: [JSONValue], unread: Int = 3, why: String? = nil) -> ScriptedEngine {
    ScriptedEngine { request, _ in
        switch request.command {
        case "push.received":
            return [ScriptedEngine.result(.object([
                "account": .string("a1"), "known": .bool(true),
                "why": .string(why ?? (notices.isEmpty ? "nothingNew" : "found")), "notices": .array(notices)
            ]))]
        case "mail.unread_count":
            return [ScriptedEngine.result(.object(["unread": .number(Double(unread))]))]
        case "accounts.list":
            return [ScriptedEngine.result(.object(["accounts": .array([
                .object(["id": .string("a1"), "name": .string("Anna"), "address": .string("anna@example.org"),
                    "provider": .string("imap")])
            ])]))]
        default:
            return [ScriptedEngine.result(.object([:]))]
        }
    }
}

/// A new-mail notice as the engine answers it (`mail.new_notices`, `push.received`), by its number.
private func mailNotice(
    _ number: Int, account: String = "a1", name: String? = "Bo", email: String = "bo@example.org",
    protected: Bool = false
) -> MailNotice {
    MailNotice(
        account: account, message: "m\(number)", from: MailAddress(name: name, email: email),
        subject: protected ? "" : "Subject \(number)", isProtected: protected, isFocused: true)
}

private func many(_ count: Int) -> String { "\(count) new messages" }

/// The notification extension's work on a push: the engine on the shared home, the notification
/// worded from what came in, and the deadline, the app's ask and iOS's warning ending it. Its timers
/// are slept on `ManualSleeps`, which each step ends by hand.
@MainActor
@Suite struct PushReceptionScenarioTests {
    let receptionWords = PushWords(
        protectedBody: "Encrypted", nothingNew: PushNoticeText(title: "Updated", body: "Nothing new")
    ) { "\($0) new messages" }

    /// A deadline that never comes within a test: the tests' hang guard.
    static func soon() -> ContinuousClock.Instant { .now + waitLimit }

    func reception(
        _ sleeps: ManualSleeps, quiet: Bool = false, container: Bool = true, homeRequests: any HomeRequests = NoHomeRequests(),
        open: @escaping @Sendable () async -> EngineOpening = { .failed(cause: "noHome") }, log: PhoneLog? = nil,
        quietNotices: QuietNotices = QuietNotices(center: DeliveredCenter())
    ) -> PushReception {
        PushReception(
            words: receptionWords, budget: hour, deadline: hour, quietNow: { quiet },
            hasContainer: { _ in container }, homeRequests: homeRequests, log: log, quietNotices: quietNotices,
            sleep: sleeps.sleep,
            open: { _ in await open() })
    }

    /// Waits until everything the push set going has ended, so nothing more can be handed over.
    func settled(_ reception: PushReception, fileID: String = #fileID, line: Int = #line) async throws {
        _ = try await finished(Task { await reception.settled() }, "the push settled", fileID: fileID, line: line)
    }

    @Test(.scenario) func aPushFromTheRelayToTheNotification() async throws {
        try await step("a push without a subscription, and one without the app group, goes out as it came") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let handed = Handed()
            let original = push([:])
            reception(sleeps).receive(original, id: "r1", appGroup: "group.example", deliver: handed.hand)
            #expect(handed.all.count == 1)
            #expect(handed.all.first === original)

            reception(sleeps, container: false).receive(push(), id: "r1", appGroup: "group.example", deliver: handed.hand)
            #expect(handed.all.count == 2)
            reception(sleeps).receive(push(), id: "r1", appGroup: nil, deliver: handed.hand)
            #expect(handed.all.count == 3)

            #expect(PushReception.subscription(["s": "sub-1"]) == "sub-1")
            #expect(PushReception.subscription(["s": ""]) == nil)
            #expect(PushReception.subscription(["s": 7]) == nil)
            #expect(PushReception.subscription(["s": String(repeating: "x", count: 129)]) == nil)
        }

        try await step("the engine opens and the work answers: one message shows its sender and opens it, several open the inbox, once") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let handed = Handed()
            let engine = pushedEngine([notice(4)])
            let closed = Mutex(0)
            let one = reception(sleeps) { .opened(engine) { closed.withLock { $0 += 1 } } }
            one.receive(push(), id: "r1", appGroup: "group.example", deliver: handed.hand)
            let content = try await handed.first()
            #expect(content?.title == "Bo" && content?.body == "Subject 4")
            #expect(content?.userInfo["account"] as? String == "a1" && content?.userInfo["message"] as? String == "m4")
            #expect(content?.threadIdentifier == "a1" && content?.badge == 3)
            try await settled(one)
            #expect(handed.all.count == 1)
            #expect(closed.withLock { $0 } == 1, "the engine is closed before the notification is handed over")
            let received = await engine.commands.first { $0.command == "push.received" }
            #expect(received?.params["payload"] == payload.base64EncodedString())
            #expect(await engine.commands.contains { $0.command == "push.shown" })

            let several = Handed()
            let many = reception(sleeps) { .opened(pushedEngine([notice(2), notice(5, name: "Cy")])) {} }
            many.receive(push(), id: "r1", appGroup: "group.example", deliver: several.hand)
            let all = try await several.first()
            #expect(all?.title == "2 new messages" && all?.body == "Cy: Subject 5")
            #expect(all?.userInfo["account"] as? String == "a1" && all?.userInfo["message"] == nil)
            try await settled(many)
        }

        try await step("nothing new comes quiet with the badge in the nothing-new words, a failed push is not quiet, keeps the generic words and is noted with the engine's code") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let quiet = Handed()
            let nothing = reception(sleeps) { .opened(pushedEngine([])) {} }
            nothing.receive(push(), id: "r1", appGroup: "group.example", deliver: quiet.hand)
            let content = try await quiet.first()
            #expect(content?.interruptionLevel == .passive && content?.sound == nil && content?.badge == 3)
            #expect(content?.title == "Updated" && content?.body == "Nothing new")
            try await settled(nothing)

            // Every nothing-new notice shares one thread; a push clears the earlier ones, never its own,
            // a later push's or a notice of mail, and its notice never waits for the clearing.
            #expect(content?.threadIdentifier == PushShowing.quietThread)
            let past = Date(timeIntervalSince1970: 1_000)
            let center = DeliveredCenter([
                DeliveredNotice(id: "old", thread: PushShowing.quietThread, date: past),
                DeliveredNotice(id: "r2", thread: PushShowing.quietThread, date: past),
                DeliveredNotice(id: "mail", thread: "a1", date: past),
                DeliveredNotice(id: "later", thread: PushShowing.quietThread, date: .distantFuture)
            ], holding: true)
            defer { center.hold.open() }
            let secondHanded = Handed()
            let second = reception(sleeps, open: { .opened(pushedEngine([])) {} }, quietNotices: QuietNotices(center: center))
            second.receive(push(), id: "r2", appGroup: "group.example", deliver: secondHanded.hand)
            let secondContent = try await secondHanded.first()
            #expect(secondContent?.threadIdentifier == PushShowing.quietThread && center.removed.withLock { $0 }.isEmpty)
            center.hold.open()
            try await settled(second)
            #expect(center.removed.withLock { $0 } == ["old"])

            let folder = PhoneLogFolder()
            defer { folder.remove() }
            let failing = ScriptedEngine { request, _ in
                request.command == "push.received" ? [ScriptedEngine.error("push_not_offered")] : [ScriptedEngine.result()]
            }
            let loud = Handed()
            let failed = reception(sleeps, open: { .opened(failing) {} }, log: folder.log)
            failed.receive(push(), id: "r1", appGroup: "group.example", deliver: loud.hand)
            let generic = try await loud.first()
            #expect(generic?.body == "New mail" && generic?.sound != nil && generic?.interruptionLevel != .passive)
            #expect(generic?.threadIdentifier != PushShowing.quietThread)
            try await settled(failed)
            #expect(folder.entries().map { $0?.cause } == ["push_not_offered"])
        }

        try await step("every why but nothing to tell is loud, what was shown is noted and the badge is the engine's count") {
            let handling = { (engine: ScriptedEngine) in
                PushHandling(payload: payload, words: words, open: Openings([.engine(engine)]).open)
            }
            let soon = Self.soon()
            for (why, quiet) in [
                ("nothingNew", true), ("allRead", true), ("alreadyAnnounced", true), ("found", false),
                ("restarted", false), ("unknownSubscription", false), ("signInFailed", false), ("serverFailed", false),
                ("outOfTime", false)
            ] {
                let showing = await handling(pushedEngine(why == "found" ? [notice(4)] : [], why: why))
                    .prepare(budget: .seconds(1), deadline: soon)
                #expect(showing?.quiet == quiet, "\(why)")
            }
            let engine = pushedEngine([], unread: 7)
            let badge = await handling(engine).prepare(budget: .seconds(1), deadline: soon)
            #expect(badge?.badge == 7)
            #expect(await engine.settingsRequests.isEmpty, "the extension never tells the engine whether Focused is on")

            let noted = pushedEngine([notice(4)])
            let openings = Openings([.engine(noted)])
            let noting = PushHandling(payload: payload, words: words, open: openings.open)
            _ = await noting.prepare(budget: .seconds(1), deadline: soon)
            await noting.noteShown(why: "found", details: true)
            await noting.close()
            await noting.close()
            let shown = await noted.commands.first { $0.command == "push.shown" }
            #expect(shown?.params == ["payload": payload.base64EncodedString(), "why": "found", "shown": "details"])
            #expect(openings.closed.withLock { $0 } == 1)
        }

        try await step("the engine closes before the notification is handed over, a close that hangs holds it back its limit at most") {
            let openings = Openings([.engine(pushedEngine([notice(4)]))])
            let handling = PushHandling(payload: payload, words: words, open: openings.open)
            _ = await handling.prepare(budget: .seconds(1), deadline: Self.soon())
            let closedWhenHanded = Mutex(-1)
            await handling.finish(why: "found", details: true) {
                closedWhenHanded.withLock { $0 = openings.closed.withLock { $0 } }
            }
            #expect(closedWhenHanded.withLock { $0 } == 1)

            let hanging = TestGate()
            defer { hanging.open() }
            let stuck = Openings([.engine(pushedEngine([notice(4)]))], closing: hanging)
            let slow = PushHandling(payload: payload, words: words, open: stuck.open)
            _ = await slow.prepare(budget: .seconds(1), deadline: Self.soon())
            let handed = Mutex(false)
            // A limit already up: the close is not waited for at all.
            let finishing = Task {
                await slow.finish(why: "found", details: true, closeLimit: .zero) { handed.withLock { $0 = true } }
            }
            _ = try await finished(finishing, "the finish")
            #expect(handed.withLock { $0 })
            #expect(!hanging.isOpen && stuck.closed.withLock { $0 } == 0, "handed over while the close hangs")
        }

        try await step("an engine that does not open leaves the generic notification with a sound, once, and is noted") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let folder = PhoneLogFolder()
            defer { folder.remove() }
            let handed = Handed()
            let silent = reception(sleeps, log: folder.log)
            silent.receive(push(), id: "r1", appGroup: "group.example", deliver: handed.hand)
            let content = try await handed.first()
            #expect(content?.body == "New mail" && content?.sound != nil)
            try await settled(silent)
            #expect(handed.all.count == 1)
            #expect(folder.entries().map { $0?.cause } == ["noHome"])
        }

        try await step("a held home is tried again, and still delivers by the deadline once; iOS's warning delivers once") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let opens = Mutex(0)
            let handed = Handed()
            let held = reception(sleeps) {
                opens.withLock { $0 += 1 }
                return .held
            }
            held.receive(push(), id: "r1", appGroup: "group.example", deliver: handed.hand)
            // The wait between tries is the test's: ending it tries the home again.
            let retry = Duration.milliseconds(250)
            try await waitUntil("the home tried and waiting") { sleeps.count(retry) == 1 }
            sleeps.end(retry)
            try await waitUntil("the home tried again") { opens.withLock { $0 } > 1 }
            // The deadline's timer comes: the push goes out as it came, once.
            try await waitUntil("the deadline's timer") { sleeps.count(hour) == 1 }
            sleeps.end(hour)
            let content = try await handed.first()
            #expect(content?.body == "New mail")
            try await settled(held)
            #expect(handed.all.count == 1)

            let warned = Handed()
            let warning = reception(sleeps) { .held }
            warning.receive(push(), id: "r1", appGroup: "group.example", deliver: warned.hand)
            warning.timeWillExpire()
            _ = try await warned.first()
            warning.timeWillExpire()
            try await settled(warning)
            #expect(warned.all.count == 1)
        }

        try await step("the app wanting the home: the extension leaves it at once, takes none the app wants, and an ask ends every push at work") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let handed = Handed()
            let asked = AskedHome()
            let engine = ScriptedEngine()
            engine.hold("push.received")
            defer { engine.release("push.received") }
            let closed = Mutex(0)
            let opened = Mutex(0)
            let atWork = reception(sleeps, homeRequests: asked) {
                let first = opened.withLock { count -> Bool in
                    defer { count += 1 }
                    return count == 0
                }
                guard first else { return .held }
                return .opened(engine) {
                    closed.withLock { $0 += 1 }
                    await engine.close()
                }
            }
            atWork.receive(push(), id: "r1", appGroup: "group.example", deliver: handed.hand)
            try await engine.whenHeld("push.received")
            // A second push comes while the first one's engine holds the home: the ask reaches both.
            atWork.receive(push(), id: "r1", appGroup: "group.example", deliver: handed.hand)
            asked.ask()
            try await waitUntilAsync("both pushes handed over") { handed.all.count == 2 }
            #expect(handed.all.allSatisfy { $0.body == "New mail" })
            #expect(closed.withLock { $0 } == 1)
            try await settled(atWork)
            #expect(asked.releases.withLock { $0 } >= 1, "the app is told the home is let go")
            #expect(asked.watching == 0, "the watch ends with the last push")

            // The app already wants the home when a push comes: it is not taken, the push goes out at once.
            let wanting = AskedHome()
            wanting.wanted.withLock { $0 = true }
            let opens = Mutex(0)
            let refused = Handed()
            let polite = reception(sleeps, homeRequests: wanting) {
                opens.withLock { $0 += 1 }
                return .failed(cause: "opened")
            }
            polite.receive(push(), id: "r1", appGroup: "group.example", deliver: refused.hand)
            try #expect(await refused.first()?.body == "New mail")
            try await settled(polite)
            #expect(opens.withLock { $0 } == 0)
            #expect(refused.all.count == 1)

            // The app asks as the push's watch begins: the push is already at work, so the ask ends it (#310).
            let asking = AskedHome(asksAsItWatches: true)
            let heldEngine = ScriptedEngine()
            heldEngine.hold("push.received")
            defer { heldEngine.release("push.received") }
            let early = Handed()
            let beginning = reception(sleeps, homeRequests: asking) { .opened(heldEngine) { await heldEngine.close() } }
            beginning.receive(push(), id: "r1", appGroup: "group.example", deliver: early.hand)
            try #expect(await early.first()?.body == "New mail")
            try await settled(beginning)
            #expect(early.all.count == 1)
        }

        try await step("under Do Not Disturb the push comes quiet, the showing's words replace the generic ones, only the first claim delivers") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let handed = Handed()
            let quietly = reception(sleeps, quiet: true)
            quietly.receive(push(), id: "r1", appGroup: "group.example", deliver: handed.hand)
            let content = try await handed.first()
            #expect(content?.interruptionLevel == .passive && content?.sound == nil)
            #expect(content?.threadIdentifier != PushShowing.quietThread, "Do Not Disturb alone is not nothing new")
            try await settled(quietly)

            let shown = Handed()
            let delivery = PushDelivery(shown.hand, original: push(), quietNow: { false })
            let showing = PushShowing(
                text: PushNoticeText(title: "Bo", body: "Lunch?"), thread: "a1", userInfo: ["account": "a1"], badge: 3,
                why: "", quiet: false)
            #expect(delivery.claim(showing))
            delivery.hand()
            let words = shown.all.first
            #expect(words?.title == "Bo" && words?.body == "Lunch?" && words?.threadIdentifier == "a1" && words?.badge == 3)
            #expect(words?.userInfo["account"] as? String == "a1" && words?.userInfo["s"] as? String == "sub-1")

            let nothing = Handed()
            let silent = PushDelivery(nothing.hand, original: push(), quietNow: { false })
            _ = silent.claim(PushShowing(text: nil, thread: nil, userInfo: [:], badge: nil, why: "", quiet: true))
            silent.hand()
            #expect(nothing.all.first?.interruptionLevel == .passive && nothing.all.first?.sound == nil)

            let first = Handed()
            let once = PushDelivery(first.hand, original: push(), quietNow: { false })
            #expect(once.claim(nil))
            #expect(!once.claim(nil))
            once.hand()
            once.hand()
            #expect(first.all.count == 1)
        }

        try await step("the notice plan: one message is one notice, a sender without name shows the address then the account, an encrypted one never shows its subject") {
            let one = NoticePlan.plan([mailNotice(4)], accountName: "Home") { "\($0) more" }
            #expect(one == [PlannedNotice(
                identifier: "outwright.mail.a1.m4", title: "Bo", body: "Subject 4", account: "a1", message: "m4")])
            var secret = mailNotice(4)
            secret.isProtected = true
            #expect(NoticePlan.plan([secret], accountName: "Home", protectedBody: "Krypterat") { "\($0) more" }.map(\.body) == ["Krypterat"])
            #expect(NoticePlan.plan([mailNotice(1, name: nil)], accountName: "Home") { "\($0)" }.map(\.title) == ["bo@example.org"])
            #expect(NoticePlan.plan([mailNotice(1, name: " ", email: "")], accountName: "Home") { "\($0)" }.map(\.title) == ["Home"])
            #expect(NoticePlan.plan([], accountName: "Home") { "\($0)" }.isEmpty)
        }

        try await step("more than ten give the summary then the newest ten oldest first, and the push's text names the newest") {
            let notices = NoticePlan.plan((1...12).map { mailNotice($0) }, accountName: "Home") { "\($0) more" }
            #expect(notices.count == 11)
            let summary = notices.first
            #expect(summary?.title == "2 more" && summary?.message == nil)
            #expect(summary?.identifier == "outwright.mail.a1.more.m12")
            #expect(notices.dropFirst().compactMap(\.message) == (3...12).map { "m\($0)" })

            #expect(NoticePlan.pushText([mailNotice(3)], accountName: "Anna", many: many) == PushNoticeText(title: "Bo", body: "Subject 3"))
            let several = NoticePlan.pushText(
                [mailNotice(2), mailNotice(4), mailNotice(9, name: "Cy")], accountName: "Anna", many: many)
            #expect(several == PushNoticeText(title: "3 new messages", body: "Cy: Subject 9"))
            var secret = mailNotice(5)
            secret.subject = "Secret plans"
            secret.isProtected = true
            for notices in [[secret], [mailNotice(1), secret]] {
                let text = NoticePlan.pushText(notices, accountName: "Anna", protectedBody: "Encrypted message", many: many)
                #expect(text?.body.contains("Secret plans") == false && text?.title.contains("Secret plans") == false)
                #expect(text?.body.hasSuffix("Encrypted message") == true)
            }
            #expect(NoticePlan.pushText([mailNotice(1, name: nil)], accountName: "Anna", many: many)?.title == "bo@example.org")
            #expect(NoticePlan.pushText([mailNotice(1, name: " ", email: "")], accountName: "Anna", many: many)?.title == "Anna")
            #expect(NoticePlan.pushText([], accountName: "Anna", many: many) == nil)
        }

        try await step("user info names account and message, a push is new mail and a reminder is not") {
            #expect(NoticePlan.userInfo(account: "a1", message: "m42") == ["account": "a1", "message": "m42"])
            #expect(NoticePlan.userInfo(account: "a1", message: nil) == ["account": "a1"])
            var info: [AnyHashable: Any] = NoticePlan.userInfo(account: "a1", message: "m42")
            info["s"] = "sub-1"
            info["aps"] = ["alert": ["loc-key": "push.newMail"]]
            #expect(NoticePlan.isNewMail(identifier: "1F2E3D4C-APNS", userInfo: info))
            #expect(NoticePlan.isNewMail(identifier: NoticePlan.identifierPrefix + "x.4", userInfo: [:]))
            #expect(!NoticePlan.isNewMail(identifier: "outwright.reminder.1", userInfo: ["event": "e"]))
        }

        try await step("a home held until the deadline tries again and gives up, delivering nothing of its own") {
            let sleeps = ManualSleeps()
            defer { sleeps.cancelAll() }
            let openings = Openings([.held, .held, .engine(pushedEngine([notice(4)]))])
            let retry = Duration.milliseconds(10)
            let handling = PushHandling(payload: payload, words: words, sleep: sleeps.sleep, open: openings.open)
            let preparing = Task { await handling.prepare(budget: .seconds(1), deadline: .now + waitLimit, retry: retry) }
            for tries in 1...2 {
                try await waitUntil("a wait before try \(tries + 1)") { sleeps.count(retry) == 1 }
                sleeps.end(retry)
                try await waitUntil("try \(tries + 1)") { openings.opened.withLock { $0 } > tries }
            }
            let showing = try await finished(preparing, "the prepare").get()
            #expect(showing?.text == PushNoticeText(title: "Bo", body: "Subject 4"))

            // Past its deadline it tries no more, and notes nothing.
            let folder = PhoneLogFolder()
            defer { folder.remove() }
            let late = Openings([.held])
            let lateHandling = PushHandling(payload: payload, words: words, log: folder.log, sleep: sleeps.sleep, open: late.open)
            let none = await lateHandling.prepare(budget: .seconds(1), deadline: .now, retry: .milliseconds(1))
            #expect(none == nil)
            await lateHandling.noteShown(why: "outOfTime", details: false)
            await lateHandling.close()
            #expect(late.closed.withLock { $0 } == 0)
            #expect(folder.entries().isEmpty)
        }
    }
}
