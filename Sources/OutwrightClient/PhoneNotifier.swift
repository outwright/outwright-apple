// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import UserNotifications

/// The notification center, as the platform's notifier has it.
public protocol NoticeCenter: Sendable {
    func add(_ request: UNNotificationRequest, done: @escaping @Sendable ((any Error)?) -> Void)
    func removePending(_ identifiers: [String])
    func removeDelivered(_ identifiers: [String])
    /// The notifications in Notification Centre.
    func delivered() async -> [DeliveredNotice]
}

/// A notification in Notification Centre: its request, its thread and when it was delivered.
public struct DeliveredNotice: Sendable, Equatable {
    public let id: String
    public let thread: String
    public let date: Date

    public init(id: String, thread: String, date: Date) {
        self.id = id
        self.thread = thread
        self.date = date
    }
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

    public func delivered() async -> [DeliveredNotice] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[DeliveredNotice], Never>) in
            UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
                continuation.resume(returning: delivered.map {
                    DeliveredNotice(
                        id: $0.request.identifier, thread: $0.request.content.threadIdentifier, date: $0.date)
                })
            }
        }
    }

    /// Asks the owner to let Outwright notify, once a process and only while the owner has not been
    /// asked yet, without waiting for the answer (`NotificationPermission`).
    public static let permission = NotificationPermission(
        readStatus: { answer in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                answer(settings.authorizationStatus == .notDetermined)
            }
        },
        ask: { answered in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                answered(granted)
            }
        })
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
    private let log: PhoneLog?

    /// `log` notes a reminder notifications refused or did not answer for (nil notes none).
    public init(
        center: any NoticeCenter = SystemNoticeCenter(),
        askOnce: @escaping @Sendable () -> Void = { SystemNoticeCenter.permission.askOnce() },
        doNotDisturb: @escaping @Sendable () -> DoNotDisturb = { DoNotDisturbDefaults.load() },
        now: @escaping @Sendable () -> Date = Date.init, answerWithin: Duration = .seconds(5), log: PhoneLog? = nil
    ) {
        self.log = log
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
            if let error { failed.mark(PhoneLog.cause(error)) }
            done.signal()
        }
        let (whole, fraction) = answerWithin.components
        guard done.wait(timeout: .now() + Double(whole) + Double(fraction) / 1e18) == .success else {
            log?.note("reminder.schedule", "noAnswer")
            throw PlatformError(text: "no answer from notifications")
        }
        if let cause = failed.cause {
            log?.note("reminder.schedule", cause)
            throw PlatformError(text: "notifications refused it (\(cause))")
        }
    }

    /// Takes the reminder `id` back, scheduled or shown.
    public func withdraw(_ id: String?) {
        guard let id else { return }
        center.removePending([id])
        center.removeDelivered([id])
    }
}

/// Whether the notification center refused the request, and the refusal's cause.
private final class Failed: @unchecked Sendable {
    private let lock = NSLock()
    private var marked: String?

    func mark(_ cause: String) { lock.withLock { marked = cause } }
    var cause: String? { lock.withLock { marked } }
}
