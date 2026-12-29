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
    /// Push could not be set up because of a fault on our side (the relay, or the provider refusing
    /// our request); `told` when the fault goes to us, so the owner hears we are fixing it.
    case ourFault(told: Bool)
    /// The mail server is not set up for push; `guide` says how its owner sets it up.
    case notSetUp(guide: URL?)
    /// Push went off by itself: what it came through went away.
    case dropped
}

/// How the account's new mail is announced while its Notifications switch is on, as the line under
/// the switch says it.
public enum NewMailArrival: Sendable, Equatable {
    /// At once, by push.
    case push
    /// As it arrives: the Mac's daemon watches the mailbox itself.
    case asItArrives
    /// When background refresh fetches it, which can be late; `why` push is not on, when known.
    case background(why: NoPushReason?)
    /// Never: background refresh is off, in Outwright's General (`inSystem` false) or in iOS's Settings.
    case refreshOff(inSystem: Bool)
}

/// Why an account whose switch is on has no push.
public enum NoPushReason: Sendable, Equatable {
    /// The mail server has no push.
    case noServerPush
    /// The mail server took push but never answered; `guide` says how its owner sets it up.
    case notSetUp(guide: URL?)
}

/// The Notifications switch of one account, shown for every account: push where the engine offers
/// push for it and push is included, local notices after a background refresh otherwise. The switch
/// itself is the engine's `notifications.<account>` setting, on for either.
@Observable @MainActor
public final class NotificationsToggleModel {
    public private(set) var isOn = false
    /// On through local notices rather than push.
    public private(set) var isLocal = false
    /// The switch is being changed, or its change is on its way through the engine (told by the
    /// `push` broadcast).
    public var isWorking: Bool {
        busy || app?.push.pushStates[account.id]?.isOnItsWay == true || (app?.push.pushShowing[account.id] ?? 0) > 0
    }
    private var busy = false
    public private(set) var message: NotificationsMessage?
    /// The setup guide of the method push last tried for the account, from the engine.
    private var setupGuide: URL?

    @ObservationIgnored private let account: EngineAccount
    @ObservationIgnored private let app: AppModel?
    /// Push is included for this user (`Offering`); without it, on is local notices only.
    public let pushIncluded: Bool

    convenience init(account: EngineAccount, app: AppModel, pushIncluded: Bool? = nil) {
        self.init(account: account, app: Optional(app), pushIncluded: pushIncluded)
    }

    /// Without an app (it went), the switch reads and changes nothing.
    init(account: EngineAccount, app: AppModel?, pushIncluded: Bool? = nil) {
        self.account = account
        self.app = app
        self.pushIncluded = pushIncluded ?? app?.modules.offering?.includes(.push) ?? true
        app?.push.toggles.append(WeakNotificationsToggle(self))
    }

    var accountID: String { account.id }

    /// The setting that is the switch.
    private var key: String { "notifications.\(account.id)" }

    public func load() async {
        await settle()
    }

    /// How new mail is announced, with Outwright's Background refresh `refreshOn` or off; nil while
    /// the switch is off.
    public func arrival(refreshOn: Bool) -> NewMailArrival? {
        guard isOn, let app else { return nil }
        guard app.capabilities.announcesNewMail else { return .asItArrives }
        guard isLocal else { return .push }
        guard refreshOn else { return .refreshOff(inSystem: false) }
        guard app.push.backgroundRefreshAllowed() else { return .refreshOff(inSystem: true) }
        if case .notSetUp(let guide) = message { return .background(why: .notSetUp(guide: guide)) }
        // What push last ended in this run says why, on a page opened again too.
        switch app.push.pushStates[account.id] {
        case .failed(code: "push_unsupported")?: return .background(why: .noServerPush)
        case .failed(code: "push_not_set_up")?: return .background(why: .notSetUp(guide: setupGuide))
        default: return .background(why: nil)
        }
    }

    /// On asks for permission to notify, then switches push on where it can, local notices
    /// otherwise; any refusal leaves it off with a message. Off switches off whichever is on.
    public func set(_ wanted: Bool) async {
        guard !isWorking, wanted != isOn else { return }
        busy = true
        defer { busy = false }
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
        let wantsPush = pushIncluded && app.capabilities.pushRegistration && app.push.support != nil
        let offered = wantsPush ? await engineOffersPush() : false
        if wantsPush, !offered, app.push.buildNamesRelay {
            // Local notices as before; the owner sees nothing, we hear of our build's fault.
            app.modules.faults?.report(Fault(
                kind: "build.push.relay", detail: "the build names a relay, and the engine offers no push"))
        }
        if offered, let support = app.push.support {
            support.registerForRemote()
            // The engine keeps the wish, takes the device token when it comes and carries the switch
            // out behind its answer; the `push` broadcast says how it went.
            switch await switchPush(wanted: true) {
            case .success:
                break
            case .failure(.engine("push_unsupported", _, _)), .failure(.engine("push_not_offered", _, _)):
                // A server none of whose ways offers push, or an engine with no push, has local notices.
                await setSwitch(true)
            case .failure(.engine("push_not_set_up", _, _)):
                // A server that took push and never answered has local notices, and says why push is not on.
                message = await failure(code: "push_not_set_up")
                await setSwitch(true)
            case .failure(let error):
                message = await failure(code: Self.code(of: error))
            }
        } else {
            await setSwitch(true)
        }
    }

    /// Asks the engine to switch the account's push on or off without waiting; once it has the wish,
    /// the switch is on its way until the broadcast says otherwise.
    private func switchPush(wanted: Bool) async -> Result<Bool, ClientError> {
        guard let app else { return .failure(.closed) }
        let id = account.id
        app.push.pushWanted[id] = wanted
        app.push.pushStates[id] = nil
        let answer = await app.onEngineResult { client throws(ClientError) in
            wanted ? try await client.enablePush(account: id, wait: false)
                : try await client.disablePush(account: id, wait: false)
        }
        if case .success = answer, app.push.pushStates[id] == nil { app.push.pushStates[id] = .pending }
        return answer
    }

    private static func code(of error: ClientError) -> String? {
        guard case .engine(let code, _, _) = error else { return nil }
        return code
    }

    /// What a refused switch on says, by the engine's code.
    private func failure(code: String?) async -> NotificationsMessage {
        switch code {
        case "push_limit": return .limit
        case "push_refused": return .serverRefused
        case "push_relay_refused", "push_relay_failed", "push_provider_refused":
            // Ours: said so, and that we know only when the report goes (the engine sends it).
            let kind = Faults.pushKind(code: code) ?? ""
            return .ourFault(told: await app?.modules.faults?.goes(kind) ?? false)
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
            if case .failure = await switchPush(wanted: false) { message = .failed }
        }
        await setSwitch(false)
    }

    /// The engine told how the account's push stands (the `push` broadcast).
    func pushChanged(_ state: PushState) async {
        guard let app else { return }
        if state.isOnItsWay {
            isOn = app.push.pushWanted[account.id] ?? isOn
            return
        }
        guard case .failed(let code) = state, code != "push_unsupported", code != "push_not_offered" else {
            await settle()
            return
        }
        if code == "push_not_set_up" {
            // Local notices instead (switched on by the broadcast), saying why push is not on.
            if app.push.pushWanted[account.id] == true { message = await failure(code: code) }
            await settle()
            return
        }
        // What the owner asked for did not happen; a failure nobody asked for is read from the engine.
        switch app.push.pushWanted[account.id] {
        case true?:
            isOn = false
            isLocal = false
            message = await failure(code: code)
        case false?:
            message = .failed
            await settle()
        case nil:
            await settle()
        }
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
        setupGuide = pushState?.guide.flatMap { $0.isEmpty ? nil : URL(string: $0) }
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
        if app.push.pushStates[account.id]?.isOnItsWay == true {
            // On its way: the switch stays where the owner put it.
            isOn = app.push.pushWanted[account.id] ?? isOn
            isLocal = false
        }
        guard app.push.support != nil else { return }
        if message == nil, !isOn, pushState?.isAddressDropped == true {
            message = .dropped
        }
    }
}
