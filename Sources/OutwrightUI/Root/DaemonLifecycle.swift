// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightClient

/// The engine as a daemon on this computer, started on demand: the Mac app (like the command line
/// and the MCP server) connects to the daemon's socket and, when none answers, starts one. The
/// daemon outlives the app and is never a login item, so there is no suspension to arrange.
public actor DaemonLifecycle: EngineHosting {
    private let home: URL
    private let start: @Sendable () async throws(EngineHostFailure) -> Void
    private let patience: Duration
    private let retry: Duration
    private let clock = ContinuousClock()
    /// The start in progress, which every request that finds no daemon waits for.
    private var starting: Task<Result<Void, EngineHostFailure>, Never>?
    /// Until when a daemon just started is given to come up, so a request arriving meanwhile waits
    /// for it instead of starting another; nil once one has answered.
    private var launchingUntil: ContinuousClock.Instant?
    /// While held, no daemon is started: an update or uninstall has stopped it on purpose.
    private var held = false

    /// `start` launches the daemon (and returns once it is launched, not once it answers); it is
    /// called once however many requests find none, and again only after a daemon has answered and
    /// then gone.
    public init(
        home: URL, start: @escaping @Sendable () async throws(EngineHostFailure) -> Void,
        patience: Duration = .seconds(10), retry: Duration = .milliseconds(50)
    ) {
        self.home = home
        self.start = start
        self.patience = patience
        self.retry = retry
    }

    public func connection() async throws(EngineHostFailure) -> any EngineConnection {
        let path: String
        do throws(ClientError) {
            path = try DaemonSocket.path(home: home)
        } catch {
            throw EngineHostFailure(reason: "the daemon's home is too long for a socket")
        }
        if let connection = await answered(path) { return connection }
        try await startIfNone()
        let deadline = clock.now.advanced(by: patience)
        while true {
            if let connection = await answered(path) { return connection }
            guard clock.now < deadline else {
                throw EngineHostFailure(reason: "the daemon did not answer")
            }
            do {
                try await Task.sleep(for: retry)
            } catch {
                throw EngineHostFailure(reason: "the wait for the daemon was cancelled")
            }
        }
    }

    /// Holds (true) or releases (false) the daemon: while held a request that finds none fails
    /// instead of starting one.
    public func hold(_ held: Bool) {
        self.held = held
    }

    /// The daemon does nothing for a suspension: it is not the app's.
    public func suspend(grace: Duration) async throws(EngineHostFailure) {}

    public func resume() async throws(EngineHostFailure) {}

    /// A connection to the daemon, nil when none answers.
    private func answered(_ path: String) async -> (any EngineConnection)? {
        guard let connection = try? await SocketConnection.connect(path: path) else { return nil }
        launchingUntil = nil
        return connection
    }

    /// Starts a daemon unless one is being started or has just been and is still coming up.
    private func startIfNone() async throws(EngineHostFailure) {
        guard !held else { throw EngineHostFailure(reason: "the daemon is stopped for an update or uninstall") }
        if let starting {
            try await starting.value.get()
            return
        }
        if let until = launchingUntil, clock.now < until { return }
        let start = start
        let task = Task { () -> Result<Void, EngineHostFailure> in
            do throws(EngineHostFailure) {
                try await start()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        starting = task
        launchingUntil = clock.now.advanced(by: patience)
        let result = await task.value
        starting = nil
        if case .failure = result { launchingUntil = nil }
        try result.get()
    }
}
