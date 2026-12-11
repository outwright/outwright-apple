// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

@preconcurrency import Engine
import Foundation
import OutwrightClient

/// The bound Go engine (Engine.xcframework) behind OutwrightClient's `EngineBinding`, with the
/// phone's services it starts on: what `EngineHost` starts, opens and calls. Lifecycle and bytes
/// are all that cross into Go. gomobile's proxies may be called from any thread.
final class GoBinding: EngineBinding, @unchecked Sendable {
    private let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    func start(home: String, build: Data) throws(BindingError) -> any BoundEngine {
        var error: NSError?
        guard let engine = AppStart(home, build, services, &error) else {
            throw BindingError(words: error?.localizedDescription ?? "the engine did not start")
        }
        return GoEngine(engine: engine)
    }

    func open(home: String, build: Data) throws(BindingError) -> any BoundEngine {
        var error: NSError?
        guard let engine = AppOpen(home, build, services, &error) else {
            throw BindingError(words: error?.localizedDescription ?? "the engine did not start")
        }
        return GoEngine(engine: engine)
    }
}

extension EngineHost {
    /// Starts the engine syncing on the phone's `services`.
    static func start(build: Data, services: AppServices, home: URL) throws(EngineHostError) -> EngineHost {
        try start(build: build, binding: GoBinding(services: services), home: home)
    }

    /// Opens the engine in the one-shot mode on the phone's `services`.
    static func once(build: Data, services: AppServices, home: URL) throws(EngineHostError) -> EngineHost {
        try once(build: build, binding: GoBinding(services: services), home: home)
    }
}

/// gomobile's engine proxy.
private final class GoEngine: BoundEngine, @unchecked Sendable {
    private let engine: AppEngine

    init(engine: AppEngine) {
        self.engine = engine
    }

    func pipe() throws(BindingError) -> any BoundPipe {
        do {
            return GoPipe(pipe: try engine.pipe())
        } catch {
            throw BindingError(words: error.localizedDescription)
        }
    }

    func suspend(millis: Int64) throws(BindingError) {
        do {
            try engine.suspend(millis)
        } catch {
            throw BindingError(words: error.localizedDescription)
        }
    }

    func resume() throws(BindingError) {
        do {
            try engine.resume()
        } catch {
            throw BindingError(words: error.localizedDescription)
        }
    }

    func refresh(account: String, deadlineMillis: Int64) throws(BindingError) -> Data {
        do {
            return try engine.refreshAccount(account, deadlineMillis: deadlineMillis)
        } catch {
            throw BindingError(words: error.localizedDescription)
        }
    }

    func interrupt() {
        engine.interrupt()
    }

    func close() {
        engine.close()
    }
}

/// gomobile's owner pipe proxy.
private final class GoPipe: BoundPipe, @unchecked Sendable {
    private let pipe: AppPipe

    init(pipe: AppPipe) {
        self.pipe = pipe
    }

    func read(_ limit: Int) throws(BindingError) -> Data {
        do {
            return try pipe.read(limit)
        } catch {
            throw BindingError(words: error.localizedDescription)
        }
    }

    func write(_ data: Data) throws(BindingError) {
        do {
            try pipe.write(data)
        } catch {
            throw BindingError(words: error.localizedDescription)
        }
    }

    func close() {
        pipe.close()
    }
}
