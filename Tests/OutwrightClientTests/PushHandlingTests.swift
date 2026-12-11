// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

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
        case .failed?, nil: return .failed
        case let .engine(engine)?:
            return .opened(engine) {
                await self.closing?.wait()
                self.closed.withLock { $0 += 1 }
            }
        }
    }
}

private let payload = Data(#"{"s":"sub-1"}"#.utf8)
private let words = PushWords(protectedBody: "Encrypted message") { "\($0) new messages" }

private func notice(_ number: Int, name: String = "Bo") -> JSONValue {
    .object([
        "account": .string("a1"), "message": .string("m\(number)"),
        "from": .object(["name": .string(name), "email": .string("bo@example.org")]),
        "subject": .string("Subject \(number)"), "protected": .bool(false), "focused": .bool(true)
    ])
}

/// An engine whose push brought `notices` (why `found`, or `nothingNew` for none), whose Inbox
/// badge counts `unread`, and whose one account is Anna's.
private func pushedEngine(_ notices: [JSONValue], unread: Int = 3) -> ScriptedEngine {
    ScriptedEngine { request, _ in
        switch request.command {
        case "push.received":
            return [ScriptedEngine.result(.object([
                "account": .string("a1"), "known": .bool(true),
                "why": .string(notices.isEmpty ? "nothingNew" : "found"), "notices": .array(notices)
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

/// A deadline that never comes within a test: the tests' hang guard.
private func soon() -> ContinuousClock.Instant { .now + waitLimit }

/// The notification extension's work on a push, on the one-shot engine.
@Suite struct PushHandlingTests {
    /// The app's engine holds the home (the app in front, or in its grace): the extension tries it
    /// again until its deadline ends the work, then delivers the push as it came, having claimed
    /// and noted nothing, so the app, running, posts its own notice and nothing is notified twice.
    @Test func testHomeHeldDeliversUnchanged() async throws {
        let openings = Openings([.held])
        let handling = PushHandling(payload: payload, words: words, open: openings.open)
        let preparing = Task { await handling.prepare(budget: .seconds(1), deadline: soon(), retry: .milliseconds(1)) }
        try await waitUntilAsync("the home tried again") { openings.opened.withLock { $0 } > 1 }
        // The deadline comes: the extension's timer ends the work.
        preparing.cancel()
        #expect(try await finished(preparing).get() == nil)
        // Past its deadline, it tries no more.
        let late = Task { await handling.prepare(budget: .seconds(1), deadline: .now, retry: .milliseconds(1)) }
        #expect(try await finished(late).get() == nil)
        await handling.noteShown(why: "outOfTime", details: false)
        await handling.close()
        #expect(openings.closed.withLock { $0 } == 0)
    }

    /// A home the app lets go of before the deadline is opened, and the push handled.
    @Test func aHomeLetGoInTimeIsOpened() async {
        let engine = pushedEngine([notice(4)])
        let openings = Openings([.held, .held, .engine(engine)])
        let handling = PushHandling(payload: payload, words: words, open: openings.open)
        let showing = await handling.prepare(budget: .seconds(1), deadline: soon(), retry: .milliseconds(10))
        #expect(showing?.text == PushNoticeText(title: "Bo", body: "Subject 4"))
    }

    /// The badge is the engine's count of the unread Inbox mail (`mail.unread_count`), which counts
    /// only Focused while the owner has Focused on and every Inbox while it is off: the extension
    /// takes it as it is and never tells the engine whether Focused is on.
    @Test func testBadgeCountsAsToday() async {
        let engine = pushedEngine([], unread: 7)
        let handling = PushHandling(payload: payload, words: words, open: Openings([.engine(engine)]).open)
        let showing = await handling.prepare(budget: .seconds(1), deadline: soon())
        #expect(showing?.badge == 7)
        #expect(await engine.settingsRequests.isEmpty)
        #expect(await engine.commands.contains { $0.command == "mail.unread_count" })
    }

    /// One new message shows its sender and subject, and its tap opens it; the push's payload and
    /// budget go to `push.received`.
    @Test func oneMessageShowsItsSenderAndOpensIt() async {
        let engine = pushedEngine([notice(4)])
        let handling = PushHandling(payload: payload, words: words, open: Openings([.engine(engine)]).open)
        let showing = await handling.prepare(budget: .milliseconds(1500), deadline: soon())
        #expect(showing == PushShowing(
            text: PushNoticeText(title: "Bo", body: "Subject 4"), thread: "a1",
            userInfo: ["account": "a1", "message": "m4"], badge: 3, why: "found"))
        let received = await engine.commands.first { $0.command == "push.received" }
        #expect(received?.params == ["payload": payload.base64EncodedString(), "budget_ms": "1500"])
    }

    /// Several name the newest and their tap opens the account's Inbox.
    @Test func severalOpenTheInbox() async {
        let engine = pushedEngine([notice(2), notice(5, name: "Cy")])
        let handling = PushHandling(payload: payload, words: words, open: Openings([.engine(engine)]).open)
        let showing = await handling.prepare(budget: .seconds(1), deadline: soon())
        #expect(showing?.text == PushNoticeText(title: "2 new messages", body: "Cy: Subject 5"))
        #expect(showing?.userInfo == ["account": "a1"])
    }

    /// Nothing new shows the push's own text, with the badge, quietly: without the filtering
    /// entitlement the notice cannot be dropped, so it goes to Notification Centre without a sound.
    @Test func nothingNewShowsThePushAsItCameQuietly() async {
        let handling = PushHandling(payload: payload, words: words, open: Openings([.engine(pushedEngine([]))]).open)
        let showing = await handling.prepare(budget: .seconds(1), deadline: soon())
        #expect(showing == PushShowing(text: nil, thread: nil, userInfo: [:], badge: 3, why: "nothingNew", quiet: true))
    }

    /// Every push the engine found nothing to tell about is quiet; new mail and every failure (where
    /// mail may be waiting) are not.
    @Test(arguments: [
        ("nothingNew", true), ("allRead", true), ("alreadyAnnounced", true), ("found", false),
        ("restarted", false), ("unknownSubscription", false), ("signInFailed", false), ("serverFailed", false),
        ("outOfTime", false)
    ])
    func quietOnlyWhenNothingToTell(why: String, quiet: Bool) async {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "push.received":
                [ScriptedEngine.result(.object([
                    "account": .string("a1"), "known": .bool(true), "why": .string(why),
                    "notices": .array(why == "found" ? [notice(4)] : [])
                ]))]
            case "mail.unread_count": [ScriptedEngine.result(.object(["unread": .number(1)]))]
            default: [ScriptedEngine.result(.object([:]))]
            }
        }
        let handling = PushHandling(payload: payload, words: words, open: Openings([.engine(engine)]).open)
        let showing = await handling.prepare(budget: .seconds(1), deadline: soon())
        #expect(showing?.quiet == quiet)
    }

    /// A push the engine could not handle at all is not quiet: mail may be waiting.
    @Test func aFailedPushIsNotQuiet() async {
        let engine = ScriptedEngine { request, _ in
            request.command == "push.received" ? [ScriptedEngine.error("push_not_offered")] : [ScriptedEngine.result()]
        }
        let handling = PushHandling(payload: payload, words: words, open: Openings([.engine(engine)]).open)
        let showing = await handling.prepare(budget: .seconds(1), deadline: soon())
        #expect(showing?.quiet == false)
    }

    /// What was shown, and why, goes to the journal through `push.shown`; then the engine closes.
    @Test func whatWasShownIsNotedThenTheEngineCloses() async {
        let engine = pushedEngine([notice(4)])
        let openings = Openings([.engine(engine)])
        let handling = PushHandling(payload: payload, words: words, open: openings.open)
        _ = await handling.prepare(budget: .seconds(1), deadline: soon())
        await handling.noteShown(why: "found", details: true)
        await handling.close()
        await handling.close()
        let shown = await engine.commands.first { $0.command == "push.shown" }
        #expect(shown?.params == ["payload": payload.base64EncodedString(), "why": "found", "shown": "details"])
        #expect(openings.closed.withLock { $0 } == 1)
    }

    /// The notification is handed over only once the engine is closed: iOS may end the extension
    /// right after, and an engine left open would hold the home's lock.
    @Test func theEngineClosesBeforeTheNotificationIsHandedOver() async {
        let engine = pushedEngine([notice(4)])
        let openings = Openings([.engine(engine)])
        let handling = PushHandling(payload: payload, words: words, open: openings.open)
        _ = await handling.prepare(budget: .seconds(1), deadline: soon())
        let closedWhenHanded = Mutex(-1)
        await handling.finish(why: "found", details: true) {
            closedWhenHanded.withLock { $0 = openings.closed.withLock { $0 } }
        }
        #expect(closedWhenHanded.withLock { $0 } == 1)
        #expect(await engine.commands.contains { $0.command == "push.shown" })
    }

    /// A close that hangs holds the notification back its limit at most: it is handed over while
    /// the close still hangs.
    @Test func aCloseThatHangsHoldsTheNotificationBackAMomentAtMost() async throws {
        let hanging = TestGate()
        defer { hanging.open() }
        let openings = Openings([.engine(pushedEngine([notice(4)]))], closing: hanging)
        let handling = PushHandling(payload: payload, words: words, open: openings.open)
        _ = await handling.prepare(budget: .seconds(1), deadline: soon())
        let handed = Mutex(false)
        // A limit already up: the close is not waited for at all.
        let finishing = Task {
            await handling.finish(why: "found", details: true, closeLimit: .zero) { handed.withLock { $0 = true } }
        }
        _ = try await finished(finishing)
        #expect(handed.withLock { $0 })
        #expect(!hanging.isOpen && openings.closed.withLock { $0 } == 0, "handed over while the close hangs")
    }

    /// A push the engine could not handle shows as it came, noted as the server's failure.
    @Test func aFailedPushShowsAsItCame() async {
        let engine = ScriptedEngine { request, _ in
            request.command == "push.received" ? [ScriptedEngine.error("push_not_offered")] : [ScriptedEngine.result()]
        }
        let handling = PushHandling(payload: payload, words: words, open: Openings([.engine(engine)]).open)
        let showing = await handling.prepare(budget: .seconds(1), deadline: soon())
        #expect(showing?.text == nil)
        #expect(showing?.why == "serverFailed")
    }

    /// An engine that does not open at all leaves the push as it came, at once.
    @Test func anEngineThatDoesNotOpenLeavesThePush() async {
        let openings = Openings([.failed])
        let handling = PushHandling(payload: payload, words: words, open: openings.open)
        #expect(await handling.prepare(budget: .seconds(1), deadline: soon()) == nil)
        #expect(openings.opened.withLock { $0 } == 1)
    }
}
