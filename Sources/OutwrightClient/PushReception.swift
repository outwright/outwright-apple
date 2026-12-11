// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import Synchronization
public import UserNotifications

/// What the notification extension does when a push comes: opens the Go engine in its one-shot
/// mode on the home the app shares with it, has it fetch the pushed account's new mail (the push
/// carries only the subscription id), and puts the sender and subject of what came in place of the
/// generic "New mail"; an encrypted message shows no subject. While the app's engine holds the home
/// the push goes out as it came: the app, running, posts its own notice. Whatever goes wrong, the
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
    /// The push taken last, and the work under way for it: what hands it over, its deadline's
    /// timer, and iOS's warning. One lock, so a warning that comes while a push is taken is never
    /// left out of what `settled()` waits for.
    private let current = Mutex<Current?>(nil)

    private struct Current {
        let delivery: PushDelivery
        let handling: PushHandling
        var running: [Task<Void, Never>]
    }

    /// `budget` is the fetch's time (iOS gives the extension about 30 s in all), `deadline` when
    /// the original goes out whatever the engine is doing; `quietNow` whether Do Not Disturb is on,
    /// `hasContainer` whether the app group's container is there, `open` opens the one-shot engine
    /// on the app group's home.
    public init(
        words: PushWords, budget: Duration = .seconds(20), deadline: Duration = .seconds(25),
        quietNow: @escaping @Sendable () -> Bool = { DoNotDisturbDefaults.load().isActive(at: Date()) },
        hasContainer: @escaping @Sendable (String) -> Bool,
        open: @escaping @Sendable (_ appGroup: String) async -> EngineOpening
    ) {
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

    /// Takes the push `original` and hands iOS its notification through `deliver`, once.
    public func receive(
        _ original: UNNotificationContent, appGroup: String?, deliver: @escaping (UNNotificationContent) -> Void
    ) {
        guard let id = Self.subscription(original.userInfo), let appGroup, hasContainer(appGroup),
            let payload = try? JSONEncoder().encode(["s": id])
        else {
            deliver(original)
            return
        }
        let delivery = PushDelivery(deliver, original: original, quietNow: quietNow)
        let open = open
        let handling = PushHandling(payload: payload, words: words) { await open(appGroup) }
        let deadline = ContinuousClock.now + deadline
        let budget = budget
        current.withLock { current in
            let work = Task {
                let showing = await handling.prepare(budget: budget, deadline: deadline)
                // Noted, the engine closed, then the notification handed over (iOS may end the
                // extension right after it).
                guard delivery.claim(showing) else { return }
                await handling.finish(why: showing?.why ?? "", details: showing?.text != nil, noting: showing != nil) {
                    delivery.hand()
                }
            }
            let timer = Task {
                try? await Task.sleep(until: deadline)
                work.cancel()
                guard delivery.claim(nil) else { return }
                await handling.finish(why: "outOfTime", details: false) { delivery.hand() }
            }
            current = Current(delivery: delivery, handling: handling, running: [work, timer])
        }
    }

    /// Returns once the work for the push taken last has ended (what handed it over, its deadline's
    /// timer and iOS's warning): a settle point, after which nothing more is handed over.
    func settled() async {
        for task in current.withLock({ $0?.running ?? [] }) { await task.value }
    }

    /// iOS is about to give up on the extension: the engine lets go of the home in the moment left
    /// (a note of it is skipped), then the generic text goes out. Should iOS end the extension first,
    /// it shows the push as it came.
    public func timeWillExpire() {
        current.withLock { current in
            guard let delivery = current?.delivery, let handling = current?.handling, delivery.claim(nil) else {
                return
            }
            let warned = Task {
                await handling.finish(why: "outOfTime", details: false, noting: false, closeLimit: .milliseconds(500)) {
                    delivery.hand()
                }
            }
            current?.running.append(warned)
        }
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
        if showing?.quiet == true || quietNow() {
            content.interruptionLevel = .passive
            content.sound = nil
        }
        return content
    }
}
