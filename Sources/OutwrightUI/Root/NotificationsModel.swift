// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
public import OutwrightClient
import UserNotifications

/// Push and notifications: the phone's side of push, asking to notify, each account's Notifications
/// switch and Do Not Disturb. `AppModel.push`.
@Observable @MainActor
public final class NotificationsModel: AppDomain {
    @ObservationIgnored weak var app: AppModel?
    /// What the phone gives push (asking to notify, registering for remote notifications); nil
    /// where push cannot work (no relay or app group, or the sample). Whether push is offered is
    /// the engine's (`push.status`).
    @ObservationIgnored public var support: PushSupport?
    /// Asks the owner to let Outwright notify, where there is no push to ask through.
    @ObservationIgnored public var notifyPermission: @Sendable () async -> Bool = {
        await NotificationsModel.askNotificationPermission()
    }
    @ObservationIgnored public var notifyAtStart = NotifyAtStart()  // `askToNotifyIfAnyOn`
    /// The device token APNs gave, and whether the engine has it on this connection.
    @ObservationIgnored public internal(set) var token: Data?
    @ObservationIgnored var tokenHanded = false
    /// The token being handed, which the next hand follows (#305).
    @ObservationIgnored var tokenHanding: Task<Task<Void, Never>?, Never>?
    /// When push was last renewed on the engine.
    @ObservationIgnored var lastRenewal: Date?
    /// The renewal under way, on the engine connection it was started on, and its number: one at a
    /// time, the next asked for meanwhile waits for it (#302).
    @ObservationIgnored var renewal: PushRenewing?
    /// How many renewals were started; how many were asked for (a test waits on it).
    @ObservationIgnored var renewalsStarted = 0
    @ObservationIgnored var renewalsAsked = 0
    /// Do Not Disturb as the bell shows it; the value itself is kept in the app group's defaults.
    public internal(set) var doNotDisturbValue = DoNotDisturb()
    @ObservationIgnored var doNotDisturbEnd: Task<Void, Never>?
    /// Waits until Do Not Disturb's end has come on the app's clock (a test moves its clock instead).
    @ObservationIgnored var doNotDisturbWait: @Sendable (_ until: Date) async -> Void = { until in
        try? await Task.sleep(for: .seconds(max(until.timeIntervalSinceNow, 0) + 0.5))
    }
    /// The reminders planned again after the bell changed.
    @ObservationIgnored var doNotDisturbReplan: Task<Void, Never>?
    /// The engine did not keep the owner's last Do Not Disturb: over the list until it keeps one or
    /// the owner taps it away.
    public var doNotDisturbNotTold = false

    init() {}
}

/// The phone's side of push: the APNs token handed to the engine (`push.token`), and push renewed
/// on the engine (`push.renew`) at most every 12 hours.
extension NotificationsModel {
    /// How often at most push is renewed.
    public static let pushRenewal: TimeInterval = 12 * 3_600

    /// APNs gave the device token, on every launch: the engine is told it now, and again at every
    /// start of the engine.
    public func pushTokenArrived(_ token: Data) async {
        self.token = token
        await handPushTokenInTurn().value?.value
    }

    /// Hands the token (`handPushToken`) beside the caller, after the hand under way: the engine
    /// takes it only once a renewal under way there ends, so the start never waits for it (#305),
    /// and hands in turn keep the token's renewal to one. Answers the hand, which answers the
    /// renewal it started.
    @discardableResult
    func handPushTokenInTurn() -> Task<Task<Void, Never>?, Never> {
        let previous = tokenHanding
        let hand = Task { [weak self] () -> Task<Void, Never>? in
            _ = await previous?.value
            return await self?.handPushToken()
        }
        tokenHanding = hand
        return hand
    }

    /// Hands the engine the token APNs gave, once per connection; the renewal it starts, if any,
    /// which runs on its own: it brings every account in step and may take long (#302).
    @discardableResult
    func handPushToken() async -> Task<Void, Never>? {
        guard app?.capabilities.pushRegistration == true, let token else { return nil }
        let handedBefore = tokenHanded
        let handed: Void? = await onEngine { client throws(ClientError) in try await client.setPushToken(token) }
        guard handed != nil else { return nil }
        tokenHanded = true
        // A renewal before the token could set nothing up: renewed now, once this launch. The token
        // handed again on this connection joins a renewal under way, which already had it.
        guard lastRenewal == nil else { return nil }
        return Task { [weak self] in
            // A renewal that finished meanwhile already had the token.
            guard let self, lastRenewal == nil else { return }
            _ = await renew(after: !handedBefore)
        }
    }

    /// Waits until the engine has the device token, for `limit` at most: switching push on right
    /// after registering can come before APNs has answered.
    func waitForPushToken(within limit: Duration = .seconds(5)) async {
        let step = Duration.milliseconds(50)
        var waited = Duration.zero
        while !tokenHanded, waited < limit {
            try? await Task.sleep(for: step)
            waited += step
        }
    }

    /// Renews push on the engine unless it was renewed within the last 12 hours: when the app comes
    /// to the front.
    public func renewPushIfDue(now: Date = Date()) async {
        guard app?.capabilities.pushRegistration == true, isPushRenewalDue(now: now) else { return }
        _ = await renew(now: now, after: false)
    }

    /// Renews push on the engine now, whenever it last was (the relay's wake while the app's engine
    /// runs); false when the engine is suspended or the renewal failed.
    @discardableResult
    public func renewPush(now: Date = Date()) async -> Bool {
        await renew(now: now, after: true)
    }

    /// A renewal on this engine connection, one at a time: with `after`, one started after this was
    /// asked (what changed since the one under way began is set up too), else the one under way.
    private func renew(now: Date = Date(), after: Bool) async -> Bool {
        guard let app, app.capabilities.pushRegistration else { return false }
        renewalsAsked += 1
        let connection = ObjectIdentifier(app.client)
        let asked = renewalsStarted
        var renewal: PushRenewal?
        while true {
            if let current = self.renewal, current.connection == connection {
                // The task clears `self.renewal` before it ends, so waiting never spins.
                let answer = await current.task.value
                guard after, current.number <= asked else { renewal = answer; break }
                continue
            }
            renewalsStarted += 1
            let number = renewalsStarted
            let task = Task { [weak self] () -> PushRenewal? in
                let answer: PushRenewal? = await self?.onEngine { client throws(ClientError) in
                    try await client.renewPush()
                }
                if self?.renewal?.number == number { self?.renewal = nil }
                return answer
            }
            self.renewal = PushRenewing(connection: connection, number: number, task: task)
            renewal = await task.value
            break
        }
        // A renewal the engine deferred (no token from APNs yet) is not counted as made: asked again soon.
        if renewal?.finished == true { lastRenewal = now }
        // An account waiting after a failure makes renewal due again when it may be tried.
        if renewal?.finished == true, let retryAt = renewal?.retryAt {
            lastRenewal = min(now, retryAt.addingTimeInterval(-Self.pushRenewal))
        }
        return renewal != nil
    }

    /// Accounts a setup brought here came with their Notifications switches on: push is renewed now,
    /// whenever it last was, and counts as not renewed until the engine finished it (before APNs's
    /// token came, its arrival renews again).
    func renewPushForAccountsBroughtHere() async {
        lastRenewal = nil
        await renewPush()
    }

    /// Whether push was not renewed within the last 12 hours (by the app, or a background refresh
    /// that said so through `pushRenewed`).
    public func isPushRenewalDue(now: Date = Date()) -> Bool {
        guard let last = lastRenewal else { return true }
        return now.timeIntervalSince(last) >= Self.pushRenewal
    }

    /// Push was renewed outside the app's engine (on the one-shot engine) at `date`.
    public func pushRenewed(at date: Date) {
        lastRenewal = date
    }
}

/// Asking the owner to let Outwright notify, and each account's Notifications switch.
extension NotificationsModel {
    /// Whether any account's Notifications switch is on, as the engine keeps them.
    nonisolated static func anyNotificationsOn(_ client: EngineClient) async -> Bool {
        let fields = (try? await client.settingsSnapshot().fields) ?? []
        return fields.contains { $0.account != nil && $0.key.hasPrefix("notifications.") && $0.value.bool == true }
    }

    /// In a build that asks at start (the Mac's), asks the owner to let Outwright notify once any
    /// account's switch is on: accounts that came with it on (set up by the command line, or before
    /// this app) never had the switch turned on here, and without the permission every notice is
    /// dropped. Asked once a run; it runs on its own, so the start does not wait for the answer.
    func askToNotifyIfAnyOn() {
        let state = notifyAtStart
        guard let app, state.enabled, !state.asked else { return }
        let client = app.client
        let ask = notifyPermission
        state.task = Task {
            guard !state.asked, await Self.anyNotificationsOn(client) else { return }
            state.asked = true
            _ = await ask()
        }
    }

    /// Asks the owner to allow notifications, where there is no push to ask through.
    nonisolated static func askNotificationPermission() async -> Bool {
        // Outside an app bundle (a test run) there is no notification centre.
        guard ["app", "appex"].contains(Bundle.main.bundleURL.pathExtension) else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]))
            ?? false
    }

    /// The account's Notifications switch, with the build's alternative.
    func notificationsToggle(for account: EngineAccount) -> NotificationsToggleModel {
        NotificationsToggleModel(account: account, app: app, alternative: app?.modules.pushAlternative)
    }

    /// A new account's notifications go on at once, as its Notifications switch would put them.
    func switchNotificationsOn(_ account: EngineAccount) async {
        await notificationsToggle(for: account).set(true)
    }
}

/// Asking to notify as the engine answers (`NotificationsModel.askToNotifyIfAnyOn`): whether this
/// build does (the Mac, which has no push to ask through), whether it was asked this run, and the
/// ask under way.
@MainActor
public final class NotifyAtStart {
    public var enabled = false
    var asked = false
    var task: Task<Void, Never>?

    public init() {}
}

/// A push renewal under way on one engine connection (`NotificationsModel.renewal`).
struct PushRenewing {
    let connection: ObjectIdentifier
    let number: Int
    let task: Task<PushRenewal?, Never>
}
