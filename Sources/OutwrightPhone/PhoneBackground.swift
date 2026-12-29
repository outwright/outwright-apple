// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient
public import OutwrightUI

/// The app's work in the background: a background refresh and the relay's wake, on the one-shot
/// engine while the app's own is suspended (`BackgroundWork`).
@MainActor
public struct PhoneBackground {
    private let app: AppModel
    private let oneShot: @Sendable () async -> OneShotOpening
    private let inBackground: @MainActor () -> Bool
    private let post: @Sendable ([PlannedNotice]) async -> Void
    private let defaults: UserDefaults
    private let log: PhoneLog?
    private let now: @Sendable () -> Date
    private let tasks: @MainActor () -> any GraceTasks
    private let wait: (@Sendable (Date) async -> Void)?

    /// `oneShot` opens the one-shot engine (the app's engine's), `inBackground` says whether iOS
    /// has the app in the background, `post` posts the new-mail notices, `log` notes a failure (nil
    /// notes none). `tasks` makes the background task each piece of work runs in; `wait` returns at
    /// a date (nil: the system's clock).
    public init(
        app: AppModel, oneShot: @escaping @Sendable () async -> OneShotOpening,
        inBackground: @escaping @MainActor () -> Bool, post: @escaping @Sendable ([PlannedNotice]) async -> Void,
        defaults: UserDefaults = .standard, log: PhoneLog? = nil, now: @escaping @Sendable () -> Date = Date.init,
        tasks: @escaping @MainActor () -> any GraceTasks = { NoGraceTasks() },
        wait: (@Sendable (Date) async -> Void)? = nil
    ) {
        self.log = log
        self.app = app
        self.oneShot = oneShot
        self.inBackground = inBackground
        self.post = post
        self.defaults = defaults
        self.now = now
        self.tasks = tasks
        self.wait = wait
    }

    /// A background refresh on the one-shot engine: every account brought in step within the
    /// refresh's time, push renewed when due, and the new mail announced. The app's own engine is
    /// suspended first (a launch into the background started it running); while it still runs (the
    /// owner came back meanwhile) the home is held and it is left to sync and announce.
    public func refresh() async {
        // The refresh's time counts from its start: the app's engine's suspension is part of it.
        let deadline = now().addingTimeInterval(BackgroundRefresh.time - BackgroundRefresh.closeReserve)
        let renew = app.push.isPushRenewalDue(now: now())
        let focusedOnly = defaults.object(forKey: SettingsKeys.focusedInbox) as? Bool ?? true
        let token = app.push.token
        let now = now
        let log = log
        let outcome = await inWindow(until: deadline, tasks: tasks(), wait: deadlineWait, oneShot: oneShot) { open in
            await suspendIfInBackground()
            return await BackgroundWork.refresh(
                open: open, until: deadline, focusedOnly: focusedOnly, renewPush: renew, token: token, log: log,
                now: now)
        }
        switch outcome {
        case .done(let batches):
            if renew { app.push.pushRenewed(at: now()) }
            await post(AppModel.plannedNotices(batches, at: now()))
        case .donePushDeferred(let batches):
            await post(AppModel.plannedNotices(batches, at: now()))
        case .held, .failed:
            return
        }
    }

    /// The relay's wake: push renewed on the app's engine while it runs in front, else on the
    /// one-shot engine; whether it was.
    public func renewPushOnWake() async -> Bool {
        if app.isEngineRunning, !inBackground() {
            return await app.push.renewPush(now: now())
        }
        let deadline = now().addingTimeInterval(BackgroundRefresh.time - BackgroundRefresh.closeReserve)
        let token = app.push.token
        let log = log
        let outcome = await inWindow(until: deadline, tasks: tasks(), wait: deadlineWait, oneShot: oneShot) { open in
            await suspendIfInBackground()
            return await BackgroundWork.renewPush(open: open, token: token, log: log)
        }
        guard outcome == .renewed else { return false }
        app.push.pushRenewed(at: now())
        return true
    }

    /// Returns at a date: the test's, or the system clock's.
    private var deadlineWait: @Sendable (Date) async -> Void {
        if let wait { return wait }
        let now = now
        return { date in try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSince(now())))) }
    }

    /// A launch into the background (iOS woke the app for a refresh or a push) starts the engine
    /// running, and no scene tells the app it is in the background: it is suspended here, so the
    /// one-shot engine can take the home and nothing stays locked when iOS suspends the app.
    private func suspendIfInBackground() async {
        guard inBackground() else { return }
        await app.sceneChanged(toActive: false, grace: BackgroundRefresh.launchGrace).value
    }
}

/// No background task: where there is no UIKit to give one (a test, a preview).
public final class NoGraceTasks: GraceTasks {
    public init() {}
    public var remaining: TimeInterval { 0 }
    public func begin(expired: @escaping @MainActor () -> Void) -> Bool { false }
    public func end() {}
}
