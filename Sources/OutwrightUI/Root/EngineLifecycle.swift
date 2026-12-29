// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient
import Synchronization

/// An engine started in this process (the Go engine's host in the app): its owner pipe, its
/// lifecycle around iOS's suspension, and the one-shot mode's refresh and close.
public protocol StartedEngine: AnyObject, Sendable {
    func connection() throws(EngineHostFailure) -> any EngineConnection
    func suspend(grace: Duration) async throws(EngineHostFailure)
    func resume() async throws(EngineHostFailure)
    /// Brings one account in step until `deadline` (the one-shot mode); a failure says its cause.
    func refresh(account: String, deadline: Date) async throws(EngineHostFailure)
    /// Ends the refresh under way at once (iOS ending the background work).
    func interrupt()
    func close()
}

/// The time a lifecycle counts its patience in, and bounds its wait for the extension's release
/// with: the system's, or a test's that moves only as the test says.
struct LifecycleClock: Sendable {
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    /// Returns once the time given has passed, to end a wait for the extension's release that
    /// never comes (nil: the wait is bound by the release alone, as a test's clock moves by hand).
    var expire: (@Sendable (Duration) async -> Void)? = { try? await Task.sleep(for: $0) }
}

/// The notices that the home is let go, counted: a wait for the next one cannot miss one told
/// since it was last looked at.
private final class ReleaseNotices: Sendable {
    private struct State {
        var count = 0
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var count: Int { state.withLock { $0.count } }

    /// A notice came (or a reason to look again).
    func post() {
        let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.count &+= 1
            defer { state.waiting = [] }
            return state.waiting
        }
        for waiter in waiting { waiter.resume() }
    }

    /// Returns once more notices have come than `seen`.
    func wait(after seen: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now = state.withLock { state -> Bool in
                guard state.count == seen else { return true }
                state.waiting.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }
}

extension EngineHostFailure {
    /// Another engine holds the home: the notification extension's, or background work's.
    public static let running = EngineHostFailure(reason: PlatformCodes.running)
}

/// The app's engine as its model reaches it: started the first time a connection is asked for,
/// and again on a later return to the front when it could not be started then; suspended and
/// resumed around the background; and the one-shot engine background work opens on the home the
/// suspended engine let go of. A home another process holds (the notification extension's
/// one-shot engine) is wanted (`HomeRequests.want`, which ends the extension's work at once) and
/// waited for until the extension says it let go, at most `patience`.
public actor EngineLifecycle: EngineHosting {
    public typealias Opening = @Sendable () async -> Result<any StartedEngine, EngineHostFailure>

    private let start: Opening
    private let once: Opening
    private let patience: Duration
    private let clock: LifecycleClock
    /// The extension's notices that it let the home go.
    private let notices = ReleaseNotices()
    private var releaseWatch: (any HomeRequestWatch)?
    /// The home's hand-over with the notification extension (#310): wanted while the app waits for
    /// it, told when the extension lets go.
    private let home: any HomeRequests
    private var host: (any StartedEngine)?
    /// The start under way, which every connection asked for meanwhile waits for.
    private var starting: Task<Result<any StartedEngine, EngineHostFailure>, Never>?
    /// The app is in the background: an engine that starts now is suspended at once, so it holds
    /// no lock when iOS suspends the app.
    private(set) var inBackground = false
    /// The background work's one-shot engine is open (or opening), and who waits for it to close.
    private var oneShotOpen = false
    /// The one-shot engine open now, which a return to the front ends (#304).
    private var openOneShot: OpenOneShot?
    private var oneShotWaiters: [CheckedContinuation<Void, Never>] = []
    /// How often the home was wanted: a trip to the background lets go only of what was wanted before it.
    private var wants = 0

    /// `start` starts the engine syncing, `once` opens it in the one-shot mode; a home held
    /// elsewhere is tried again each time the extension lets it go, for `patience`.
    public init(
        start: @escaping Opening, once: @escaping Opening,
        patience: Duration = .seconds(30), home: any HomeRequests = NoHomeRequests()
    ) {
        self.init(
            start: start, once: once, patience: patience, clock: LifecycleClock(), home: home)
    }

    /// As above, the patience counted and the tries spaced on `clock` (a test's moves only as it says).
    init(
        start: @escaping Opening, once: @escaping Opening, patience: Duration, clock: LifecycleClock,
        home: any HomeRequests = NoHomeRequests()
    ) {
        self.home = home
        self.start = start
        self.once = once
        self.patience = patience
        self.clock = clock
        let notices = notices
        releaseWatch = home.watchReleased { notices.post() }
    }

    deinit {
        releaseWatch?.end()
    }

    /// Waits for the extension to let the home go: a notice told after `seen`, or `deadline`.
    private func released(after seen: Int, until deadline: ContinuousClock.Instant) async {
        let notices = notices
        let remaining = deadline - clock.now()
        let bound = clock.expire.map { expire in Task { await expire(remaining); notices.post() } }
        await notices.wait(after: seen)
        bound?.cancel()
    }

    private func wantHome() {
        wants &+= 1
        home.want()
    }

    private func started() async throws(EngineHostFailure) -> any StartedEngine {
        if let host { return host }
        // The background work's one-shot engine holds the home until it closes.
        await oneShotClosed()
        if let host { return host }
        let start = starting ?? Task { await startHeldOrNot() }
        starting = start
        let result = await start.value
        starting = nil
        return try result.get()
    }

    /// The start, tried again while another process holds the home (in front only: in the
    /// background the engine is not needed until the next return to the front). Started in the
    /// background, it is suspended before anyone waiting for the start goes on.
    private func startHeldOrNot() async -> Result<any StartedEngine, EngineHostFailure> {
        let deadline = clock.now().advanced(by: patience)
        // The count is read before each try, so a release told while it runs is never missed.
        var seen = notices.count
        var result = await start()
        while case .failure(.running) = result, !inBackground, clock.now() < deadline {
            // The notification extension at work on a push lets go when asked (#310).
            wantHome()
            await released(after: seen, until: deadline)
            seen = notices.count
            result = await start()
        }
        guard case .success(let started) = result else { return result }
        if host == nil { host = started }
        if inBackground {
            try? await started.suspend(grace: .zero)
        }
        return result
    }

    public func connection() async throws(EngineHostFailure) -> any EngineConnection {
        try await started().connection()
    }

    /// The engine closed itself: what is left of it is closed (waiting for its locks to be let go),
    /// and the next connection asked for starts a new one.
    public func discard() -> Bool {
        guard let closed = host else { return false }
        host = nil
        closed.close()
        return true
    }

    /// An engine not started has nothing to suspend; one that starts in the background is
    /// suspended once started.
    public func suspend(grace: Duration) async throws(EngineHostFailure) {
        inBackground = true
        // A wait for the extension's release ends: the app goes on to let the home go.
        notices.post()
        // Let go only of the want of this trip: one made since belongs to a return that came meanwhile.
        let wanted = wants
        defer { if wants == wanted { home.letGo() } }
        // One starting is suspended once started (suspending twice does nothing).
        var current = host
        if current == nil, let starting { current = try? await starting.value.get() }
        guard let host = current else { return }
        try await host.suspend(grace: grace)
    }

    /// An engine not started is started by the next connection asked for. Background work on the
    /// one-shot engine is ended first, at once (interrupted and closed: it holds the home until
    /// then, and the owner never waits for it, #304); and a start under way, which may be
    /// suspending the engine it started in the background. A home the notification extension
    /// holds is asked for and tried again for `patience`.
    public func resume() async throws(EngineHostFailure) {
        inBackground = false
        if let open = openOneShot {
            await open.end()
            closedOneShot(open)
        }
        await oneShotClosed()
        if let starting { _ = await starting.value }
        guard let host else { return }
        let deadline = clock.now().advanced(by: patience)
        var seen = notices.count
        while true {
            do throws(EngineHostFailure) {
                try await host.resume()
                return
            } catch {
                guard error == .running, !inBackground, clock.now() < deadline else { throw error }
            }
            wantHome()
            await released(after: seen, until: deadline)
            seen = notices.count
        }
    }

    /// The one-shot engine for background work (a background refresh, the relay's wake), on the
    /// home the app's own engine let go of when it was suspended: held while the app's engine runs
    /// (in front, or not suspended yet) or another one-shot engine is open, here or in the
    /// notification extension. Its close lets the home go again, and a resume waits for it.
    public func oneShot() async -> OneShotOpening {
        // An engine starting meanwhile ends (and is suspended) before the home is tried.
        _ = await starting?.value
        guard inBackground, !oneShotOpen else { return .held }
        oneShotOpen = true
        let opened = await once()
        let host: any StartedEngine
        switch opened {
        case .success(let started): host = started
        case .failure(let failure):
            closedOneShot()
            return failure == .running ? .held : .failed(cause: failure.reason)
        }
        let connection: any EngineConnection
        do throws(EngineHostFailure) {
            connection = try host.connection()
        } catch {
            host.close()
            closedOneShot()
            return .failed(cause: error.reason)
        }
        let open = OpenOneShot(host: host, connection: connection)
        // The app came to the front while it opened: the home is its engine's again.
        guard inBackground else {
            await open.end()
            closedOneShot()
            return .held
        }
        openOneShot = open
        return .opened(OneShotEngine(
            connection: connection,
            refresh: { account, deadline throws(PlatformError) in
                do throws(EngineHostFailure) {
                    try await host.refresh(account: account, deadline: deadline)
                } catch {
                    throw PlatformError(text: error.reason)
                }
            },
            close: { [weak self] in
                await open.close()
                await self?.closedOneShot(open)
            },
            interrupt: { host.interrupt() }))
    }

    /// `open` closed: the home is let go, unless a return to the front already counted it so.
    private func closedOneShot(_ open: OpenOneShot) {
        guard openOneShot === open else { return }
        closedOneShot()
    }

    private func closedOneShot() {
        oneShotOpen = false
        openOneShot = nil
        let waiting = oneShotWaiters
        oneShotWaiters = []
        for waiter in waiting { waiter.resume() }
    }

    /// Returns once no one-shot engine is open.
    private func oneShotClosed() async {
        guard oneShotOpen else { return }
        await withCheckedContinuation { oneShotWaiters.append($0) }
    }
}

/// The one-shot engine open for background work, closed once, by its work or by a return to the
/// front, whichever comes first; the other waits for that close.
private final class OpenOneShot: Sendable {
    private let host: any StartedEngine
    private let connection: any EngineConnection
    private let closing = Mutex<Task<Void, Never>?>(nil)

    init(host: any StartedEngine, connection: any EngineConnection) {
        self.host = host
        self.connection = connection
    }

    /// Interrupts the work under way at once, then closes, so every call still waiting fails.
    func end() async {
        host.interrupt()
        await close()
    }

    func close() async {
        let (host, connection) = (host, connection)
        let task = closing.withLock { closing in
            if let closing { return closing }
            let task = Task {
                await connection.close()
                host.close()
            }
            closing = task
            return task
        }
        await task.value
    }
}
