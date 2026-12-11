// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import UserNotifications

/// The notification center, as the platform's notifier has it.
public protocol NoticeCenter: Sendable {
    func add(_ request: UNNotificationRequest, done: @escaping @Sendable ((any Error)?) -> Void)
    func removePending(_ identifiers: [String])
    func removeDelivered(_ identifiers: [String])
}

/// The phone's notification center.
public struct SystemNoticeCenter: NoticeCenter {
    public init() {}

    public func add(_ request: UNNotificationRequest, done: @escaping @Sendable ((any Error)?) -> Void) {
        UNUserNotificationCenter.current().add(request, withCompletionHandler: done)
    }

    public func removePending(_ identifiers: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    public func removeDelivered(_ identifiers: [String]) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    /// Asks the owner to let Outwright notify, once a process and only while the owner has not been
    /// asked yet, without waiting for the answer (`NotificationPermission`).
    public static let permission = NotificationPermission(
        readStatus: { answer in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                answer(settings.authorizationStatus == .notDetermined)
            }
        },
        ask: { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in } })
}

/// Reminders as local notifications, their info as the notification's user info. The owner is asked
/// to let Outwright notify when the first reminder is handed over, never before. Under the bell's
/// Do Not Disturb, now and still when the reminder fires, it comes quietly; the engine hands every
/// reminder over again when the bell changes (`sync.reminders_again`).
public final class PhoneNotifier: Sendable {
    private let center: any NoticeCenter
    private let askOnce: @Sendable () -> Void
    private let doNotDisturb: @Sendable () -> DoNotDisturb
    private let now: @Sendable () -> Date
    private let answerWithin: Duration

    public init(
        center: any NoticeCenter = SystemNoticeCenter(),
        askOnce: @escaping @Sendable () -> Void = { SystemNoticeCenter.permission.askOnce() },
        doNotDisturb: @escaping @Sendable () -> DoNotDisturb = { DoNotDisturbDefaults.load() },
        now: @escaping @Sendable () -> Date = Date.init, answerWithin: Duration = .seconds(5)
    ) {
        self.center = center
        self.askOnce = askOnce
        self.doNotDisturb = doNotDisturb
        self.now = now
        self.answerWithin = answerWithin
    }

    /// Schedules the reminder `id` for `atUnix`; one whose time has passed is not shown late, and
    /// one scheduled under `id` before goes.
    public func schedule(
        _ id: String?, atUnix: Int64, title: String?, body: String?, info: String?
    ) throws(PlatformError) {
        guard let id else { throw PlatformError(text: "no id") }
        askOnce()
        let now = now()
        let fire = Date(timeIntervalSince1970: TimeInterval(atUnix))
        guard let seconds = PlatformCodes.reminderDelay(fire: fire, now: now) else {
            center.removePending([id])
            return
        }
        let userInfo = PlatformCodes.notificationInfo(info ?? "")
        let content = UNMutableNotificationContent()
        content.title = title ?? ""
        // The times in the phone's own language and clock.
        content.body = PlatformCodes.reminderBody(
            info: userInfo, fallback: body ?? "", now: now, locale: .autoupdatingCurrent, zone: .autoupdatingCurrent)
        content.userInfo = userInfo
        let quiet = doNotDisturb()
        if quiet.isActive(at: now) && quiet.isActive(at: fire) {
            content.interruptionLevel = .passive
        } else {
            content.sound = .default
        }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        let done = DispatchSemaphore(value: 0)
        let failed = Failed()
        center.add(request) { error in
            if error != nil { failed.mark() }
            done.signal()
        }
        let (whole, fraction) = answerWithin.components
        guard done.wait(timeout: .now() + Double(whole) + Double(fraction) / 1e18) == .success else {
            throw PlatformError(text: "no answer from notifications")
        }
        if failed.isMarked { throw PlatformError(text: "notifications refused it") }
    }

    /// Takes the reminder `id` back, scheduled or shown.
    public func withdraw(_ id: String?) {
        guard let id else { return }
        center.removePending([id])
        center.removeDelivered([id])
    }
}

/// Whether the notification center refused the request.
private final class Failed: @unchecked Sendable {
    private let lock = NSLock()
    private var marked = false

    func mark() { lock.withLock { marked = true } }
    var isMarked: Bool { lock.withLock { marked } }
}
