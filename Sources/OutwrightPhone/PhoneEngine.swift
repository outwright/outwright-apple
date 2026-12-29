// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightUI
public import OutwrightClient

/// The app's Go engine as its model reaches it (EngineLifecycle, which waits for a home the
/// notification extension holds): started on the app group's home with the build's values and the
/// phone's services, off the main thread (opening the store and replaying the queue take time).
public typealias PhoneEngine = EngineLifecycle

extension EngineLifecycle {
    /// The phone's engine on `home`, asking the notification extension for it through
    /// `homeRequests` when it holds it: `binding` gives the bound engine with the phone's services
    /// (with Bonjour while `syncing`, for the app), nil when they cannot be made.
    public static func phone(
        build: Data, home: @escaping @Sendable () throws(EngineHostError) -> URL, patience: Duration = .seconds(30),
        homeRequests: any HomeRequests = NoHomeRequests(),
        binding: @escaping @Sendable (_ syncing: Bool) -> (any EngineBinding)?
    ) -> EngineLifecycle {
        EngineLifecycle(
            start: { await HostedEngine.open(build: build, home: home, syncing: true, binding: binding) },
            once: { await HostedEngine.open(build: build, home: home, syncing: false, binding: binding) },
            patience: patience, home: homeRequests)
    }
}

/// What a test build's launch hooks do on the app's engine before the app reads it (the accounts a
/// test starts with), apart from the interface's `LaunchHooks`, which knows no engine host: the
/// app shell's own. Only the end-to-end build has such a hook.
@MainActor
public protocol EngineLaunchHooks: AnyObject {
    /// The app's engine is there and nothing has read it yet; the app reads it once this returns.
    func engineReady(_ engine: PhoneEngine) async
}

/// The Go engine's host as the lifecycle sees it.
final class HostedEngine: StartedEngine {
    private let host: EngineHost

    private init(host: EngineHost) {
        self.host = host
    }

    /// Starts the engine syncing, or opens it in the one-shot mode, off the cooperative pool.
    static func open(
        build: Data, home: @escaping @Sendable () throws(EngineHostError) -> URL, syncing: Bool,
        binding: @escaping @Sendable (Bool) -> (any EngineBinding)?
    ) async -> Result<any StartedEngine, EngineHostFailure> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let binding = binding(syncing) else {
                    continuation.resume(returning: .failure(EngineHostFailure(reason: "no services for the engine")))
                    return
                }
                do throws(EngineHostError) {
                    let place = try home()
                    let host =
                        syncing
                        ? try EngineHost.start(build: build, binding: binding, home: place)
                        : try EngineHost.once(build: build, binding: binding, home: place)
                    continuation.resume(returning: .success(HostedEngine(host: host)))
                } catch {
                    continuation.resume(returning: .failure(Self.failure(error)))
                }
            }
        }
    }

    private static func failure(_ error: EngineHostError) -> EngineHostFailure {
        error == .running ? .running : EngineHostFailure(reason: "\(error)")
    }

    func connection() throws(EngineHostFailure) -> any EngineConnection {
        do throws(EngineHostError) {
            return try host.connection()
        } catch {
            throw Self.failure(error)
        }
    }

    func suspend(grace: Duration) async throws(EngineHostFailure) {
        do throws(EngineHostError) {
            try await host.suspend(grace: grace)
        } catch {
            throw Self.failure(error)
        }
    }

    func resume() async throws(EngineHostFailure) {
        do throws(EngineHostError) {
            try await host.resume()
        } catch {
            throw Self.failure(error)
        }
    }

    func refresh(account: String, deadline: Date) async throws(EngineHostFailure) {
        do throws(EngineHostError) {
            _ = try await host.refresh(account: account, deadline: deadline)
        } catch {
            throw EngineHostFailure(reason: PhoneLog.cause(error))
        }
    }

    func interrupt() {
        host.interrupt()
    }

    func close() {
        host.close()
    }
}
