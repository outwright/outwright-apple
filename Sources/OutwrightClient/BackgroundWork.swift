// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// The one-shot engine as the app's background work has it: the owner's connection, one account
/// brought in step until a deadline (the binding's refresh, which the protocol has no command for),
/// and how to close it, letting go of the home.
public struct OneShotEngine: Sendable {
    public let connection: any EngineConnection
    public let refresh: @Sendable (_ account: String, _ deadline: Date) async -> Void
    public let close: @Sendable () async -> Void
    /// Ends the refresh under way at once, as iOS ending the background work needs.
    public let interrupt: @Sendable () -> Void

    public init(
        connection: any EngineConnection,
        refresh: @escaping @Sendable (_ account: String, _ deadline: Date) async -> Void,
        close: @escaping @Sendable () async -> Void,
        interrupt: @escaping @Sendable () -> Void = {}
    ) {
        self.connection = connection
        self.refresh = refresh
        self.close = close
        self.interrupt = interrupt
    }
}

/// What opening the one-shot engine for background work came to: the engine, a home another
/// engine holds (the app's own in front, or the notification extension's), or a failure.
public enum OneShotOpening: Sendable {
    case opened(OneShotEngine)
    case held
    case failed
}

/// One account's new mail to announce, oldest first, and the account's name for a sender that has
/// none.
public struct AccountNotices: Sendable, Equatable {
    public var account: String
    public var name: String
    public var notices: [MailNotice]

    public init(account: String, name: String, notices: [MailNotice]) {
        self.account = account
        self.name = name
        self.notices = notices
    }
}

/// The new mail the app announces itself (`mail.new_notices`), wherever it asks: an account with
/// push on is left to its pushes and never claimed here, so nothing is notified twice; with Focused
/// on only the Focused mail of what is claimed is announced (the Other is claimed and dropped).
public enum NewMailClaims {
    /// Claims each account's new mail; nothing when it cannot be told which accounts push.
    public static func claim(on client: EngineClient, accounts: [EngineAccount], focusedOnly: Bool) async
        -> [AccountNotices] {
        guard !accounts.isEmpty, let status = try? await client.pushStatus() else { return [] }
        var batches: [AccountNotices] = []
        for account in accounts where status.account(account.id)?.isEnabled != true {
            guard let claimed = try? await client.newNotices(account: account.id) else { continue }
            let notices = focusedOnly ? claimed.filter(\.isFocused) : claimed
            guard !notices.isEmpty else { continue }
            let name = account.name.isEmpty ? account.address : account.name
            batches.append(AccountNotices(account: account.id, name: name, notices: notices))
        }
        return batches
    }
}

/// How a background refresh ended: the home was held, the engine did not open, or it did, with
/// the new mail to announce.
public enum BackgroundOutcome: Sendable, Equatable {
    case held
    case failed
    case done([AccountNotices])
    /// As `done`, but the push renewal asked for could not be finished: it is to be asked again soon.
    case donePushDeferred([AccountNotices])
}

/// How the relay's wake ended: push renewed, renewal deferred (to be asked again soon), the home
/// held (renewal skipped), or a failure.
public enum PushWakeOutcome: Sendable, Equatable {
    case renewed
    case deferred
    case held
    case failed
}

/// The app's work in the background on the one-shot engine (opened while its own engine is
/// suspended): background app refresh, and the relay's wake renewing push. Each opens the engine,
/// does its work and closes it again.
public enum BackgroundWork {
    /// What a refresh keeps back of its time for claiming the notices and closing.
    static let noticeTime: TimeInterval = 2

    /// The accounts a background refresh brings in step: every one but those waiting for the owner
    /// to sign in again, which would only fail.
    public static func accountsToRefresh(_ accounts: [EngineAccount]) -> [EngineAccount] {
        accounts.filter { $0.sync.state != .signInNeeded }
    }

    /// A background refresh until `deadline`: each account in turn with an even share of what is
    /// left (so one slow server cannot take it all), push renewed when `renewPush`, then the new
    /// mail claimed (`NewMailClaims`). Its task cancelled, the account under way is interrupted and
    /// the engine closed at once.
    public static func refresh(
        open: @Sendable () async -> OneShotOpening, until deadline: Date, focusedOnly: Bool, renewPush: Bool,
        token: Data? = nil, now: @Sendable () -> Date = Date.init
    ) async -> BackgroundOutcome {
        let engine: OneShotEngine
        switch await open() {
        case .held: return .held
        case .failed: return .failed
        case .opened(let opened): engine = opened
        }
        let client = EngineClient(connection: engine.connection, name: "Outwright background", version: "1")
        guard (try? await client.start()) != nil else {
            await engine.close()
            return .failed
        }
        // This launch's token first: push lost on the way (mail without a push) is made again with it.
        if let token { try? await client.setPushToken(token) }
        let accounts = (try? await client.accounts()) ?? []
        let end = deadline.addingTimeInterval(-noticeTime)
        let refreshing = accountsToRefresh(accounts)
        // iOS ending the refresh interrupts the account under way, so the engine closes at once.
        await withTaskCancellationHandler {
            for (index, account) in refreshing.enumerated() where !Task.isCancelled {
                let left = end.timeIntervalSince(now())
                guard left > 0 else { break }
                let share = left / Double(refreshing.count - index)
                await engine.refresh(account.id, now().addingTimeInterval(share))
            }
        } onCancel: {
            engine.interrupt()
        }
        guard !Task.isCancelled else {
            // What came is claimed by the next refresh or the app's return; push asked for is still
            // to be renewed.
            await engine.close()
            return renewPush ? .donePushDeferred([]) : .done([])
        }
        var deferred = false
        if renewPush, !Task.isCancelled {
            // A renewal naming a retry is not counted as made: the app renews when it comes to the
            // front, and learns when.
            let renewal = try? await client.renewPush()
            deferred = renewal?.finished != true || renewal?.retryAt != nil
        }
        let batches = await NewMailClaims.claim(on: client, accounts: accounts, focusedOnly: focusedOnly)
        await engine.close()
        return deferred ? .donePushDeferred(batches) : .done(batches)
    }

    /// The relay's wake: push renewed now on the one-shot engine (`push.renew`), with this launch's
    /// device token handed first when there is one, then closed. While another engine holds the
    /// home it is skipped.
    public static func renewPush(
        open: @Sendable () async -> OneShotOpening, token: Data? = nil
    ) async -> PushWakeOutcome {
        let engine: OneShotEngine
        switch await open() {
        case .held: return .held
        case .failed: return .failed
        case .opened(let opened): engine = opened
        }
        let client = EngineClient(connection: engine.connection, name: "Outwright background", version: "1")
        var outcome = PushWakeOutcome.failed
        if (try? await client.start()) != nil {
            if let token { try? await client.setPushToken(token) }
            if let renewal = try? await client.renewPush() {
                outcome = renewal.finished && renewal.retryAt == nil ? .renewed : .deferred
            }
        }
        await engine.close()
        return outcome
    }
}

/// `mail.new_notices`' answer.
private struct NewNotices: Decodable, Sendable {
    let notices: [MailNotice]

    enum CodingKeys: String, CodingKey { case notices }

    init(from decoder: any Decoder) throws {
        let answer = try decoder.container(keyedBy: CodingKeys.self)
        notices = try answer.decodeIfPresent([MailNotice].self, forKey: .notices) ?? []
    }
}

extension EngineClient {
    /// Claims the account's unread Inbox mail that came since it was last asked, oldest first, each
    /// message answered once (`mail.new_notices`).
    public func newNotices(account: String) async throws(ClientError) -> [MailNotice] {
        try await call("mail.new_notices", ["account": account], as: NewNotices.self).value.notices
    }
}
