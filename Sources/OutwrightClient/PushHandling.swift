// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// What opening the one-shot engine came to: the owner's connection to it and how to close it,
/// a home another engine holds (the app's), or a failure and its cause (`PhoneLog.cause`).
public enum EngineOpening: Sendable {
    case opened(any EngineConnection, close: @Sendable () async -> Void)
    case held
    case failed(cause: String)
}

/// The words a push's notification is worded in: a protected message's body, "N new messages", and
/// the notice that goes out quietly when the push brought nothing new to tell about.
public struct PushWords: Sendable {
    public let protectedBody: String
    public let nothingNew: PushNoticeText
    public let many: @Sendable (Int) -> String

    public init(protectedBody: String, nothingNew: PushNoticeText, many: @escaping @Sendable (Int) -> String) {
        self.protectedBody = protectedBody
        self.nothingNew = nothingNew
        self.many = many
    }
}

/// What a push's notification shows: its words (nil keeps the push's own), the thread it is grouped
/// in, what its tap opens, the app icon's number when known, why (the journal's), and whether it
/// goes out quietly: the engine found nothing to tell about, and without the filtering entitlement
/// the notice cannot be dropped, so it lands in Notification Centre without a sound.
public struct PushShowing: Sendable, Equatable {
    public var text: PushNoticeText?
    public var thread: String?
    public var userInfo: [String: String]
    public var badge: Int?
    public var why: String
    public var quiet: Bool

    public init(
        text: PushNoticeText?, thread: String?, userInfo: [String: String], badge: Int?, why: String,
        quiet: Bool = false
    ) {
        self.text = text
        self.thread = thread
        self.userInfo = userInfo
        self.badge = badge
        self.why = why
        self.quiet = quiet
    }

    /// The thread every nothing-new notice is grouped in, so they stack as one and `QuietNotices` finds them.
    public static let quietThread = "outwright.nothing-new"

    /// The engine's whys for a push it handled and found nothing to tell about.
    static let nothingToTell: Set<String> = ["nothingNew", "allRead", "alreadyAnnounced"]
}

/// The notification extension's work on one push, on the one-shot engine: it opens the engine
/// (waiting until its deadline while the app's engine holds the home), has `push.received` fetch
/// the pushed account's new mail, words the notification with `NoticePlan`, reads the badge
/// (`mail.unread_count`), notes what was shown (`push.shown`) and closes the engine.
public actor PushHandling {
    /// How long noting what was shown may take: the notification waits for it.
    static let noteLimit = Duration.seconds(2)

    private let payload: Data
    private let words: PushWords
    private let open: @Sendable () async -> EngineOpening
    private let log: PhoneLog?
    /// How a held home waits to be tried again: nil is the real clock, a test passes its own.
    private let sleep: (@Sendable (Duration) async throws -> Void)?
    private var client: EngineClient?
    private var closeEngine: (@Sendable () async -> Void)?
    /// `close` was called: nothing opens from now on.
    private var isClosed = false

    /// `log` notes a failure (nil notes none), `sleep` the wait between tries of a held home (nil is
    /// the real clock).
    public init(
        payload: Data, words: PushWords, log: PhoneLog? = nil,
        sleep: (@Sendable (Duration) async throws -> Void)? = nil,
        open: @escaping @Sendable () async -> EngineOpening
    ) {
        self.sleep = sleep
        self.payload = payload
        self.words = words
        self.log = log
        self.open = open
    }

    /// What the push's notification shows; nil keeps the push as it came: the home stayed held until
    /// `deadline` (the app, running, posts its own notice), or the engine did not open. `budget` is
    /// what `push.received` may spend fetching; `retry` how often a held home is tried again.
    public func prepare(budget: Duration, deadline: ContinuousClock.Instant, retry: Duration = .milliseconds(250))
        async -> PushShowing? {
        guard let client = await opened(deadline: deadline, retry: retry) else { return nil }
        let received: PushReceived
        do throws(ClientError) {
            _ = try await client.start()
            received = try await client.pushReceived(payload: payload, budget: budget)
        } catch {
            // The journal takes only push.received's whys; the engine's own code goes to the log.
            log?.note("push.received", PhoneLog.cause(error))
            return PushShowing(text: nil, thread: nil, userInfo: [:], badge: try? await client.unreadCount(),
                why: PushReceived.serverFailed)
        }
        var showing = PushShowing(
            text: nil, thread: nil, userInfo: [:], badge: nil, why: received.why,
            quiet: received.notices.isEmpty && PushShowing.nothingToTell.contains(received.why))
        // The notice cannot be dropped (no filtering entitlement, #64), so it says nothing new came.
        if showing.quiet { showing.text = words.nothingNew }
        if let first = received.notices.first {
            let account = (try? await client.accounts())?.first { $0.id == first.account }
            let name = account.map { $0.name.isEmpty ? $0.address : $0.name } ?? ""
            showing.text = NoticePlan.pushText(
                received.notices, accountName: name, protectedBody: words.protectedBody, many: words.many)
            showing.thread = first.account
            showing.userInfo = NoticePlan.userInfo(
                account: first.account, message: received.notices.count == 1 ? first.message : nil)
        }
        showing.badge = try? await client.unreadCount()
        return showing
    }

    /// Notes in the journal what the notification showed (`details`: the words `prepare` gave) and
    /// why; nothing when the engine is not open. Waits at most `noteLimit`.
    public func noteShown(why: String, details: Bool) async {
        guard let client else { return }
        let payload = payload
        await Self.within(Self.noteLimit) {
            try? await client.notePushShown(payload: payload, why: why, shown: details ? "details" : "plain")
        }
    }

    /// How long closing the engine may hold the notification back.
    public static let closeLimit = Duration.seconds(2)

    /// The push's end: what was shown noted (unless not `noting`), the engine closed (waited for
    /// at most `closeLimit`), and only then `deliver`: iOS may end the extension the moment the
    /// notification is handed over, and an engine still open would hold the home's lock.
    public func finish(
        why: String, details: Bool, noting: Bool = true, closeLimit: Duration = PushHandling.closeLimit,
        deliver: @Sendable () -> Void
    ) async {
        if noting { await noteShown(why: why, details: details) }
        await Self.within(closeLimit) { await self.close() }
        deliver()
    }

    /// Closes the engine, letting go of the home; once.
    public func close() async {
        isClosed = true
        let close = closeEngine
        closeEngine = nil
        client = nil
        await close?()
    }

    /// The engine's client once it opened, tried again while the home is held until `deadline`.
    private func opened(deadline: ContinuousClock.Instant, retry: Duration) async -> EngineClient? {
        if let client { return client }
        while !Task.isCancelled, !isClosed {
            switch await open() {
            case let .opened(connection, close):
                // Closed while it opened (the deadline came): the engine lets go at once.
                if isClosed {
                    await close()
                    return nil
                }
                let client = EngineClient(connection: connection, name: "Outwright notifications", version: "1")
                self.client = client
                closeEngine = close
                return client
            case .failed(let cause):
                log?.note("push.open", cause)
                return nil
            case .held:
                guard ContinuousClock.now + retry < deadline else { return nil }
                if let sleep { try? await sleep(retry) } else { try? await Task.sleep(for: retry) }
            }
        }
        return nil
    }

    /// Runs `body`, waiting for it at most `limit`.
    private static func within(_ limit: Duration, _ body: @escaping @Sendable () async -> Void) async {
        let (stream, done) = AsyncStream<Void>.makeStream()
        let work = Task {
            await body()
            done.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            done.finish()
        }
        for await _ in stream {}
        timer.cancel()
        _ = work
    }
}
