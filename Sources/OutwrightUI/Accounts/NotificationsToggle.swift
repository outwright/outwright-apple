// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import Observation
import OutwrightClient

/// What the phone gives push: asking the owner to let Outwright notify, and registering for
/// remote notifications (APNs then answers with the token, `NotificationsModel.pushTokenArrived`).
/// Whether push is offered for an account, on, or why not is the engine's (`push.*`).
@MainActor
public final class PushSupport {
    let askPermission: @Sendable () async -> Bool
    let registerForRemote: @MainActor () -> Void

    public init(
        askPermission: @escaping @Sendable () async -> Bool, registerForRemote: @escaping @MainActor () -> Void
    ) {
        self.askPermission = askPermission
        self.registerForRemote = registerForRemote
    }
}

/// Why the Notifications switch did not stay where it was put.
public enum NotificationsMessage: Sendable, Equatable {
    /// The owner has not let Outwright notify.
    case permissionDenied
    /// Push is on for as many mailboxes as the relay takes.
    case limit
    /// Switching on failed for another reason, or switching off did not reach the servers.
    case failed
    /// Local notices could not be switched on the phone.
    case notChanged
    /// The mail server refused to set up push.
    case serverRefused
    /// The mail server is not set up for push; `guide` says how its owner sets it up.
    case notSetUp(guide: URL?)
    /// Push went off by itself: what it came through went away.
    case dropped
}

/// The Notifications switch of one account, shown for every account: push where the engine offers
/// push for it and push is included, local notices after a background refresh otherwise. The switch
/// itself is the engine's `notifications.<account>` setting, on for either.
@Observable @MainActor
public final class NotificationsToggleModel {
    public private(set) var isOn = false
    /// On through local notices rather than push.
    public private(set) var isLocal = false
    public private(set) var isWorking = false
    public private(set) var message: NotificationsMessage?
    /// Whether the build's alternative is shown: where push from the server is not on (missing,
    /// failed, or not tried), or where the account already uses it.
    public private(set) var showsAlternative = false

    @ObservationIgnored private let account: EngineAccount
    @ObservationIgnored private let app: AppModel?
    @ObservationIgnored private let alternative: (any PushAlternative)?
    /// Push is included for this user (`Offering`); without it, on is local notices only.
    public let pushIncluded: Bool

    /// How often, and how far apart, switching on asks again while the engine has no device token yet.
    static let tokenTries = 10
    static let tokenWait = Duration.milliseconds(500)

    convenience init(
        account: EngineAccount, app: AppModel, pushIncluded: Bool? = nil, alternative: (any PushAlternative)? = nil
    ) {
        self.init(account: account, app: Optional(app), pushIncluded: pushIncluded, alternative: alternative)
    }

    /// Without an app (it went), the switch reads and changes nothing.
    init(
        account: EngineAccount, app: AppModel?, pushIncluded: Bool? = nil, alternative: (any PushAlternative)? = nil
    ) {
        self.account = account
        self.app = app
        self.alternative = alternative
        self.pushIncluded = pushIncluded ?? app?.modules.offering?.includes(.push) ?? true
    }

    /// The setting that is the switch.
    private var key: String { "notifications.\(account.id)" }

    public func load() async {
        await settle()
    }

    /// On asks for permission to notify, then switches push on where it can, local notices
    /// otherwise; any refusal leaves it off with a message. Off switches off whichever is on.
    public func set(_ wanted: Bool) async {
        guard !isWorking, wanted != isOn else { return }
        isWorking = true
        defer { isWorking = false }
        message = nil
        if wanted {
            await switchOn()
        } else {
            await switchOff()
        }
        await settle()
    }

    private func switchOn() async {
        guard let app else { return }
        isOn = true
        let allowed = await (app.push.support?.askPermission ?? app.push.notifyPermission)()
        guard allowed else {
            isOn = false
            message = .permissionDenied
            return
        }
        if pushIncluded, app.capabilities.pushRegistration, let support = app.push.support,
            await engineOffersPush() {
            support.registerForRemote()
            await app.push.waitForPushToken()
            switch await enablePush() {
            case .success, .failure(.engine("push_unsupported", _, _)), .failure(.engine("push_not_offered", _, _)):
                // A server none of whose ways offers push (asked only here), or an engine with no
                // push, has local notices.
                await setSwitch(true)
            case .failure(let error):
                message = await failure(error)
            }
        } else {
            await setSwitch(true)
        }
    }

    /// Switches push on, asking again for a few seconds while the engine has no device token yet.
    private func enablePush() async -> Result<Bool, ClientError> {
        guard let app else { return .failure(.closed) }
        let id = account.id
        var answer = Result<Bool, ClientError>.failure(.closed)
        for attempt in 1...Self.tokenTries {
            answer = await app.onEngineResult { client throws(ClientError) in try await client.enablePush(account: id) }
            guard case .failure(.engine("no_device_token", _, _)) = answer, attempt < Self.tokenTries else { break }
            try? await Task.sleep(for: Self.tokenWait)
        }
        return answer
    }

    /// What a refused switch on says, by the engine's code.
    private func failure(_ error: ClientError) async -> NotificationsMessage {
        guard case .engine(let code, _, _) = error else { return .failed }
        switch code {
        case "push_limit": return .limit
        case "push_refused": return .serverRefused
        case "push_not_set_up":
            let guide = await status()?.guide.flatMap { $0.isEmpty ? nil : URL(string: $0) }
            return .notSetUp(guide: guide)
        default: return .failed
        }
    }

    private func switchOff() async {
        guard let app else { return }
        isOn = false
        if app.push.support != nil, await status()?.isEnabled == true {
            // Off whatever the servers answer: the engine forgets the subscription either way.
            let id = account.id
            let off = await app.onEngineResult { client throws(ClientError) in
                try await client.disablePush(account: id)
            }
            if case .failure = off { message = .failed }
        }
        await setSwitch(false)
    }

    /// Keeps the switch in the engine's setting; a refusal says the change was not made.
    private func setSwitch(_ isOn: Bool) async {
        guard let app else { return }
        let key = key
        let set = await app.onEngineResult { client throws(ClientError) in try await client.setSetting(key, to: isOn) }
        if case .failure = set, message == nil { message = .notChanged }
    }

    /// Whether the engine offers push at all (a relay): read from what it holds, no server asked.
    private func engineOffersPush() async -> Bool {
        guard let app else { return false }
        let id = account.id
        let status = await app.onEngine { client throws(ClientError) in try await client.pushStatus(account: id) }
        return status?.isOffered == true
    }

    /// Push's state for the account; nil when the engine could not say.
    private func status() async -> PushAccountStatus? {
        guard let app else { return nil }
        let id = account.id
        let status = await app.onEngine { client throws(ClientError) in try await client.pushStatus(account: id) }
        return status?.account(id)
    }

    private func settle() async {
        guard let app else { return }
        let key = key
        let pushState = app.push.support == nil ? nil : await status()
        let pushed = pushState?.isEnabled == true
        let setting = await app.onEngine { client throws(ClientError) in try await client.setting(key) } ?? nil
        let switched = setting?.bool == true
        let dropped = pushIncluded && pushState?.isAddressDropped == true
        if !pushed, switched, dropped, message == nil {
            // Push went by itself (the address it came through is gone): the switch goes off with it.
            message = .dropped
            await setSwitch(false)
            isOn = false
            isLocal = false
        } else {
            isOn = pushed || switched
            isLocal = !pushed && switched
        }
        guard app.push.support != nil else { return }
        if message == nil, !isOn, pushState?.isAddressDropped == true {
            message = .dropped
        }
        // A failure is not kept between visits, so push not on is what counts as missing.
        let missesPush = pushIncluded && !pushed
        guard let alternative, alternative.offers(account) else {
            showsAlternative = false
            return
        }
        // In use, it stays reachable even where push is no longer included, so its address can be removed.
        showsAlternative = missesPush ? true : await alternative.isInUse(account.id)
    }
}
