// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// Why the bound engine refused a call, in its own words, which carry no secret.
public struct BindingError: Error, Sendable, Equatable {
    public let words: String

    public init(words: String) {
        self.words = words
    }
}

/// The bound engine's owner pipe (gomobile's `AppPipe`), as the app implements it: its calls block,
/// and may come from any thread.
public protocol BoundPipe: AnyObject, Sendable {
    func read(_ limit: Int) throws(BindingError) -> Data
    func write(_ data: Data) throws(BindingError)
    func close()
}

/// The bound engine (gomobile's `AppEngine`), as the app implements it: lifecycle and bytes are
/// all that cross into Go.
public protocol BoundEngine: AnyObject, Sendable {
    func pipe() throws(BindingError) -> any BoundPipe
    func suspend(millis: Int64) throws(BindingError)
    func resume() throws(BindingError)
    func refresh(account: String, deadlineMillis: Int64) throws(BindingError) -> Data
    /// Ends the refresh under way at once (iOS ending the background work).
    func interrupt()
    func close()
}

/// The bound engine's two ways in, with the phone's services the binding carries: started syncing
/// (the app), or opened in the one-shot mode (the notification extension, background work).
public protocol EngineBinding: Sendable {
    func start(home: String, build: Data) throws(BindingError) -> any BoundEngine
    func open(home: String, build: Data) throws(BindingError) -> any BoundEngine
}

/// Why the engine could not be started or reached.
public enum EngineHostError: Error, Equatable, Sendable {
    /// The engine's home is not there (no app group's container and no Application Support).
    case noHome
    /// The engine did not start; its words, which carry no secret.
    case start(String)
    /// Another engine (the app's) holds the home.
    case running
    /// The engine answered an error to a lifecycle call.
    case engine(String)
}

/// The Go engine inside this process (the app's, or the notification extension's): started on the
/// app group's home with the build's values and the phone's services, reached only through the
/// protocol over its owner pipe.
public final class EngineHost: Sendable {
    private let engine: any BoundEngine

    private init(engine: any BoundEngine) {
        self.engine = engine
    }

    /// The engine's home: in the app group's container (found by `container`) when the build has
    /// one, so the app and its extension share it; else in the app's own Application Support.
    public static func home(
        appGroup: String?, container: (String) -> URL?, applicationSupport: URL?
    ) throws(EngineHostError) -> URL {
        if let appGroup, let shared = container(appGroup) {
            return shared.appending(path: "engine", directoryHint: .isDirectory)
        }
        guard let applicationSupport else { throw .noHome }
        return applicationSupport.appending(path: "engine", directoryHint: .isDirectory)
    }

    /// The engine's home on this phone, from the file manager.
    public static func home(appGroup: String?) throws(EngineHostError) -> URL {
        let files = FileManager.default
        return try home(
            appGroup: appGroup, container: { files.containerURL(forSecurityApplicationGroupIdentifier: $0) },
            applicationSupport: files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
    }

    /// Starts the engine syncing (the app).
    public static func start(build: Data, binding: any EngineBinding, home: URL) throws(EngineHostError) -> EngineHost {
        try open(home: home, syncing: true) { path throws(BindingError) in try binding.start(home: path, build: build) }
    }

    /// Opens the engine in the one-shot mode (the notification extension, background work): it
    /// syncs nothing until `refresh`.
    public static func once(build: Data, binding: any EngineBinding, home: URL) throws(EngineHostError) -> EngineHost {
        try open(home: home, syncing: false) { path throws(BindingError) in try binding.open(home: path, build: build) }
    }

    private static func open(
        home: URL, syncing: Bool, _ body: (String) throws(BindingError) -> any BoundEngine
    ) throws(EngineHostError) -> EngineHost {
        do throws(BindingError) {
            return EngineHost(engine: try body(home.path(percentEncoded: false)))
        } catch {
            throw error.words == PlatformCodes.running ? .running : .start(error.words)
        }
    }

    /// The owner's own connection, for an `EngineClient`.
    public func connection() throws(EngineHostError) -> any EngineConnection {
        do throws(BindingError) {
            return PipeConnection(pipe: try engine.pipe())
        } catch {
            throw .engine(error.words)
        }
    }

    /// Readies the engine for iOS to suspend the app: what runs gets `grace` to end.
    public func suspend(grace: Duration) async throws(EngineHostError) {
        let (seconds, attoseconds) = grace.components
        let millis = seconds.multipliedReportingOverflow(by: 1_000)
        let total = millis.partialValue.addingReportingOverflow(attoseconds / 1_000_000_000_000_000)
        let bounded = millis.overflow || total.overflow ? Int64.max : total.partialValue
        let engine = engine
        try await Self.blocking { () throws(BindingError) in try engine.suspend(millis: bounded) }
    }

    /// Undoes `suspend`.
    public func resume() async throws(EngineHostError) {
        let engine = engine
        try await Self.blocking { () throws(BindingError) in try engine.resume() }
    }

    /// Brings one account in step until `deadline`; the JSON of what came.
    public func refresh(account: String, deadline: Date) async throws(EngineHostError) -> Data {
        let millis = (deadline.timeIntervalSince1970 * 1_000).rounded()
        let bounded = millis.isFinite && abs(millis) < 9e15 ? Int64(millis) : 0
        let engine = engine
        return try await Self.blocking { () throws(BindingError) in
            try engine.refresh(account: account, deadlineMillis: bounded)
        }
    }

    /// Ends the refresh under way at once, and any after it.
    public func interrupt() {
        engine.interrupt()
    }

    /// Stops the engine and lets its locks go.
    public func close() {
        engine.close()
    }

    /// A call into Go that may wait, off the cooperative pool.
    private static func blocking<T: Sendable>(
        _ body: @escaping @Sendable () throws(BindingError) -> T
    ) async throws(EngineHostError) -> T {
        let result: Result<T, EngineHostError> = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do throws(BindingError) {
                    continuation.resume(returning: .success(try body()))
                } catch {
                    // A home another engine took meanwhile (a resume after the extension's one-shot).
                    let words = error.words
                    continuation.resume(returning: .failure(words == PlatformCodes.running ? .running : .engine(words)))
                }
            }
        }
        return try result.get()
    }
}

/// The owner pipe as the protocol client's byte stream; Go's blocking reads run off the
/// cooperative pool, one at a time.
private final class PipeConnection: EngineConnection, Sendable {
    private let pipe: any BoundPipe
    private let reads = DispatchQueue(label: "app.outwright.engine.read")
    private let writes = DispatchQueue(label: "app.outwright.engine.write")

    init(pipe: any BoundPipe) {
        self.pipe = pipe
    }

    func read() async throws(ClientError) -> Data {
        let pipe = pipe
        let result: Result<Data, ClientError> = await withCheckedContinuation { continuation in
            reads.async {
                do throws(BindingError) {
                    continuation.resume(returning: .success(try pipe.read(1 << 16)))
                } catch {
                    continuation.resume(returning: .failure(.closed))
                }
            }
        }
        return try result.get()
    }

    func write(_ data: Data) async throws(ClientError) {
        let pipe = pipe
        let result: Result<Void, ClientError> = await withCheckedContinuation { continuation in
            writes.async {
                do throws(BindingError) {
                    try pipe.write(data)
                    continuation.resume(returning: .success(()))
                } catch {
                    continuation.resume(returning: .failure(.closed))
                }
            }
        }
        try result.get()
    }

    func close() async {
        pipe.close()
    }
}
