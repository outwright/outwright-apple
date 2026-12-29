// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import Synchronization
public import UserNotifications

/// What the notification extension does when a push comes: opens the Go engine in its one-shot
/// mode on the home the app shares with it, has it fetch the pushed account's new mail (the push
/// carries only the subscription id), and puts the sender and subject of what came in place of the
/// generic "New mail"; an encrypted message shows no subject. While the app's engine holds the home,
/// or once the app asks for it back, the push goes out as it came: the app, running, posts its own
/// notice. Whatever goes wrong, the
/// generic notification is delivered, in time, and the engine is closed so the extension holds no
/// lock.
public final class PushReception: Sendable {
    /// The longest subscription id a push may carry.
    static let maxSubscriptionID = 128

    private let words: PushWords
    private let budget: Duration
    private let deadline: Duration
    private let quietNow: @Sendable () -> Bool
    private let hasContainer: @Sendable (String) -> Bool
    private let open: @Sendable (String) async -> EngineOpening
    private let log: PhoneLog?
    private let quietNotices: QuietNotices
    /// How the deadline's timer sleeps: nil is the real clock, a test passes its own and ends it by hand.
    private let sleep: (@Sendable (Duration) async throws -> Void)?
    /// The app asking for the home back, watched while a push is at work.
    private let homeRequests: any HomeRequests
    /// The pushes at work, and the watch on the app's asks while any is: one lock, so an ask or
    /// iOS's warning that comes while a push is taken is never left out of what `settled()` waits
    /// for. The watch is begun and ended outside it, as its ask takes it.
    private let pushes = Mutex(Pushes())

    private struct Pushes {
        /// Each push taken and not yet handed over with its engine closed, by its key.
        var atWork: [Int: Push] = [:]
        var next = 0
        /// The work set going since the reception was last idle: what hands a push over, its
        /// deadline's timer, an ask's and iOS's warning's.
        var running: [Task<Void, Never>] = []
        /// The app's requests for the home, watched while any push may hold the engine.
        var watch: (any HomeRequestWatch)?
        /// A watch is on or being begun.
        var watching = false
    }

    private struct Push {
        let delivery: PushDelivery
        let handling: PushHandling
        /// Its work and its deadline's timer.
        var tasks: [Task<Void, Never>]
    }

    /// `budget` is the fetch's time (iOS gives the extension about 30 s in all), `deadline` when
    /// the original goes out whatever the engine is doing; `quietNow` whether Do Not Disturb is on,
    /// `hasContainer` whether the app group's container is there, `homeRequests` the app asking for
    /// the home back, `open` opens the one-shot engine on the app group's home; `log` notes a
    /// failure (nil notes none), `sleep` the deadline's timer (nil is the real clock).
    public init(
        words: PushWords, budget: Duration = .seconds(20), deadline: Duration = .seconds(25),
        quietNow: @escaping @Sendable () -> Bool = { DoNotDisturbDefaults.load().isActive(at: Date()) },
        hasContainer: @escaping @Sendable (String) -> Bool, homeRequests: any HomeRequests = NoHomeRequests(),
        log: PhoneLog? = nil, quietNotices: QuietNotices = QuietNotices(),
        sleep: (@Sendable (Duration) async throws -> Void)? = nil,
        open: @escaping @Sendable (_ appGroup: String) async -> EngineOpening
    ) {
        self.sleep = sleep
        self.homeRequests = homeRequests
        self.log = log
        self.quietNotices = quietNotices
        self.words = words
        self.budget = budget
        self.deadline = deadline
        self.quietNow = quietNow
        self.hasContainer = hasContainer
        self.open = open
    }

    /// The push's subscription id (`s`), when it carries a usable one.
    public static func subscription(_ userInfo: [AnyHashable: Any]) -> String? {
        guard let id = userInfo["s"] as? String, !id.isEmpty, id.utf8.count <= maxSubscriptionID else { return nil }
        return id
    }

    /// Takes the push `original`, whose request is `id`, and hands iOS its notification through
    /// `deliver`, once.
    public func receive(
        _ original: UNNotificationContent, id request: String, appGroup: String?,
        deliver: @escaping (UNNotificationContent) -> Void
    ) {
        guard let id = Self.subscription(original.userInfo), let appGroup, hasContainer(appGroup),
            let payload = try? JSONEncoder().encode(["s": id])
        else {
            deliver(original)
            return
        }
        let delivery = PushDelivery(deliver, original: original, quietNow: quietNow)
        let homeRequests = homeRequests
        let handling = PushHandling(payload: payload, words: words, log: log, sleep: sleep) { [weak self] in
            await self?.openUnlessWanted(appGroup) ?? .held
        }
        // The earlier nothing-new notices go alongside the engine's work, never this push's own or a
        // later push's, so nothing waits for it.
        let notices = quietNotices
        let begun = Date()
        let clearing = Task { await notices.clear(keeping: request, before: begun) }
        let span = deadline
        let sleep = sleep
        let deadline = ContinuousClock.now + deadline
        let budget = budget
        // The push is at work before the watch begins, so an ask that comes as it begins ends it.
        let begins = pushes.withLock { pushes -> Bool in
            if pushes.atWork.isEmpty { pushes.running = [] }
            pushes.next &+= 1
            let key = pushes.next
            let work = Task { [weak self] in
                let showing = await handling.prepare(budget: budget, deadline: deadline)
                // Noted, the engine closed, then the notification handed over (iOS may end the
                // extension right after it).
                guard delivery.claim(showing) else { return }
                await handling.finish(why: showing?.why ?? "", details: showing?.text != nil, noting: showing != nil) {
                    homeRequests.released()
                    delivery.hand()
                }
                self?.ended(key)
            }
            let timer = Task { [weak self] in
                if let sleep { try? await sleep(span) } else { try? await Task.sleep(until: deadline) }
                work.cancel()
                guard delivery.claim(nil) else { return }
                await handling.finish(why: "outOfTime", details: false) {
                    homeRequests.released()
                    delivery.hand()
                }
                self?.ended(key)
            }
            pushes.atWork[key] = Push(delivery: delivery, handling: handling, tasks: [work, timer])
            pushes.running += [work, timer, clearing]
            defer { pushes.watching = true }
            return !pushes.watching
        }
        if begins { beginWatch() }
    }

    /// Begins the watch on the app's asks (the push is at work already), then checks the want.
    private func beginWatch() {
        let watch = homeRequests.watch { [weak self] in self?.endAll(why: "homeAsked") }
        // Every push ended while the watch began: no one is left to hear an ask.
        let unneeded = pushes.withLock { pushes -> (any HomeRequestWatch)? in
            guard pushes.atWork.isEmpty else {
                pushes.watch = watch
                return nil
            }
            pushes.watching = false
            return watch
        }
        unneeded?.end()
        // The watch is on before the check, so an ask between the check and the engine's open is seen.
        if homeRequests.isWanted() { endAll(why: "homeWanted") }
    }

    /// The one-shot engine, unless the app wants the home: then it is never opened, and the push goes
    /// out as it came.
    private func openUnlessWanted(_ appGroup: String) async -> EngineOpening {
        guard !homeRequests.isWanted() else {
            endAll(why: "homeWanted")
            return .held
        }
        return await open(appGroup)
    }

    /// The push under `key` is handed over, its engine closed: its timer ends, and with the last
    /// push at work the watch on the app's asks.
    private func ended(_ key: Int) {
        let unneeded = pushes.withLock { pushes -> (any HomeRequestWatch)? in
            for task in pushes.atWork[key]?.tasks ?? [] { task.cancel() }
            pushes.atWork[key] = nil
            // A watch being begun is ended by whoever begins it.
            guard pushes.atWork.isEmpty, let watch = pushes.watch else { return nil }
            pushes.watch = nil
            pushes.watching = false
            return watch
        }
        unneeded?.end()
    }

    /// Every push at work ends now: its work and its deadline's timer end, the engine lets go of the
    /// home (a note of it is skipped, within `closeLimit`) and the push goes out as it came. The app
    /// asks for the home (it came to the front, or starts, #310): in front, it posts its own notice.
    private func endAll(why: String, closeLimit: Duration = PushHandling.closeLimit) {
        pushes.withLock { pushes in
            for (key, push) in pushes.atWork where push.delivery.claim(nil) {
                for task in push.tasks { task.cancel() }
                let (delivery, handling, homeRequests) = (push.delivery, push.handling, homeRequests)
                let ending = Task { [weak self] in
                    // The engine closed, the app is told the home is let go, then the push goes out.
                    await handling.finish(why: why, details: false, noting: false, closeLimit: closeLimit) {
                        homeRequests.released()
                        delivery.hand()
                    }
                    self?.ended(key)
                }
                pushes.running.append(ending)
            }
        }
    }

    /// Returns once the work for the pushes taken has ended (what handed each over, its deadline's
    /// timer, an ask's and iOS's warning's): a settle point, after which nothing more is handed over.
    func settled() async {
        for task in pushes.withLock({ $0.running }) { await task.value }
    }

    /// iOS is about to give up on the extension: every engine lets go of the home in the moment
    /// left (a note of it is skipped), then the generic text goes out. Should iOS end the extension
    /// first, it shows the push as it came.
    public func timeWillExpire() {
        endAll(why: "outOfTime", closeLimit: .milliseconds(500))
    }
}

/// Calls the content handler once: on the engine's answer, the deadline or iOS's warning,
/// whichever comes first. Unchecked because UserNotifications does not mark the handler and the
/// content Sendable; both are only touched here, the handler at most once under the lock, and
/// iOS takes the handler's call on any thread.
public final class PushDelivery: @unchecked Sendable {
    private let handler: (UNNotificationContent) -> Void
    private let original: UNNotificationContent
    private let quietNow: @Sendable () -> Bool
    private let lock = NSLock()
    private var done = false
    /// The content `hand` gives iOS, claimed; under `lock`.
    private var claimed: UNNotificationContent?

    public init(
        _ handler: @escaping (UNNotificationContent) -> Void, original: UNNotificationContent,
        quietNow: @escaping @Sendable () -> Bool
    ) {
        self.handler = handler
        self.original = original
        self.quietNow = quietNow
    }

    /// Claims the delivery for the first caller only (the engine's answer, the deadline or iOS's
    /// warning), with its content: the original, with the showing's words when it has some, the app
    /// icon's number when known, quiet when there was nothing to tell or under Do Not Disturb. False
    /// for every later caller.
    public func claim(_ showing: PushShowing?) -> Bool {
        let first = lock.withLock { () -> Bool in
            defer { done = true }
            return !done
        }
        guard first else { return false }
        let content = content(showing)
        lock.withLock { claimed = content }
        return true
    }

    /// Hands the claimed content to iOS, once.
    public func hand() {
        let content = lock.withLock { () -> UNNotificationContent? in
            defer { claimed = nil }
            return claimed
        }
        guard let content else { return }
        handler(content)
    }

    private func content(_ showing: PushShowing?) -> UNNotificationContent {
        guard let content = original.mutableCopy() as? UNMutableNotificationContent else { return original }
        if let showing {
            if let text = showing.text {
                content.title = text.title
                content.body = text.body
            }
            if let thread = showing.thread { content.threadIdentifier = thread }
            content.userInfo = content.userInfo.merging(showing.userInfo) { _, tapped in tapped }
            if let badge = showing.badge { content.badge = NSNumber(value: badge) }
        }
        // Nothing to tell, or Do Not Disturb as the app keeps it: the notification still lands in
        // Notification Centre, quietly.
        if showing?.quiet == true { content.threadIdentifier = PushShowing.quietThread }
        if showing?.quiet == true || quietNow() {
            content.interruptionLevel = .passive
            content.sound = nil
        }
        return content
    }
}
