// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import CoreFoundation
import Darwin
public import Foundation
import Synchronization

/// The app asking the notification extension for the engine's home (#310): the app, coming to the
/// front or starting, finds the home held and wants it; the extension, at work on a push, closes its
/// one-shot engine at once and delivers what it has, so the owner never waits for its fetch, and
/// says when the home is let go. The app's want is a lock the extension can see, so a push that
/// comes while the app wants the home never takes it.
public protocol HomeRequests: Sendable {
    /// The app wants the home: marks it wanted (until `letGo`) and asks whoever holds it to let it go.
    func want()
    /// The app no longer wants the home (it is suspended).
    func letGo()
    /// Whether the app wants the home now.
    func isWanted() -> Bool
    /// Calls `asked` each time the home is asked for, until the watch returned is ended.
    func watch(_ asked: @escaping @Sendable () -> Void) -> any HomeRequestWatch
    /// Tells the app the extension has let the home go.
    func released()
    /// Calls `done` each time the home is told released, until the watch returned is ended.
    func watchReleased(_ done: @escaping @Sendable () -> Void) -> any HomeRequestWatch
}

/// A watch on the home's requests; `end` stops it, once.
public protocol HomeRequestWatch: Sendable {
    func end()
}

/// No one to ask, and nothing asked: a build or a test without an app group.
public struct NoHomeRequests: HomeRequests {
    public init() {}
    public func want() {}
    public func letGo() {}
    public func isWanted() -> Bool { false }
    public func watch(_ asked: @escaping @Sendable () -> Void) -> any HomeRequestWatch { NoWatch() }
    public func released() {}
    public func watchReleased(_ done: @escaping @Sendable () -> Void) -> any HomeRequestWatch { NoWatch() }

    private struct NoWatch: HomeRequestWatch {
        func end() {}
    }
}

/// The home's requests as Darwin notifications named under the app group, which cross between the
/// app and its extension and carry nothing but their names, and the want as an advisory lock on a
/// file in the app group's container: held exclusively by the app while it wants the home, tried
/// (never waited for) by the extension. A lock dies with its process, so an app killed while it
/// wanted the home leaves nothing wanted.
public final class DarwinHomeRequests: HomeRequests {
    private let askedName: String
    private let releasedName: String
    private let file: @Sendable () -> String?
    /// The wanting file's descriptor while the app wants the home.
    private let wanting = Mutex<Int32?>(nil)

    /// `directory` is the folder of the wanted mark (the app group's container when nil).
    public init(appGroup: String, directory: URL? = nil) {
        askedName = appGroup + ".engine.home-asked"
        releasedName = appGroup + ".engine.home-released"
        file = {
            let folder = directory ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            return folder?.appendingPathComponent("engine.home-wanted").path
        }
    }

    /// Where the wanted mark is kept is `file`'s (a test's).
    init(appGroup: String, file: @escaping @Sendable () -> String?) {
        askedName = appGroup + ".engine.home-asked"
        releasedName = appGroup + ".engine.home-released"
        self.file = file
    }

    public func want() {
        wanting.withLock { descriptor in
            if descriptor == nil { descriptor = takeWant() }
        }
        Self.post(askedName)
    }

    /// How often the want is tried while the extension looks at the mark, which it does for a moment.
    static let wantTries = 100_000

    /// Takes the want: tried again while the extension's look (a shared lock) holds it, so a look at
    /// the wrong moment never costs the app its want. Nil when it cannot be kept at all.
    private func takeWant() -> Int32? {
        for _ in 0..<Self.wantTries {
            guard let path = file() else { return nil }
            do {
                return try Self.lock(path, exclusive: true)
            } catch {
                guard error == .locked else { return nil }
                sched_yield()
            }
        }
        return nil
    }

    public func letGo() {
        closeFile()
    }

    /// Closes the wanting file, which ends its lock as the end of a process does.
    func closeFile() {
        wanting.withLock { descriptor in
            if let open = descriptor { close(open) }
            descriptor = nil
        }
    }

    public func isWanted() -> Bool {
        guard let path = file() else { return false }
        do {
            let descriptor = try Self.lock(path, exclusive: false)
            close(descriptor)
            return false
        } catch {
            return error == .locked
        }
    }

    public func watch(_ asked: @escaping @Sendable () -> Void) -> any HomeRequestWatch {
        DarwinWatch(name: askedName, asked: asked)
    }

    public func released() {
        Self.post(releasedName)
    }

    public func watchReleased(_ done: @escaping @Sendable () -> Void) -> any HomeRequestWatch {
        DarwinWatch(name: releasedName, asked: done)
    }

    private static func post(_ name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }

    private enum LockError: Error {
        /// Another descriptor holds the lock.
        case locked
        case failed
    }

    /// Opens `path` and takes the lock without waiting; the descriptor, locked, or why not.
    private static func lock(_ path: String, exclusive: Bool) throws(LockError) -> Int32 {
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw .failed }
        // A call cut short by a signal is tried again, a few times at most.
        for _ in 0..<8 {
            if flock(descriptor, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 { return descriptor }
            let why = errno
            if why == EINTR { continue }
            close(descriptor)
            throw why == EWOULDBLOCK ? .locked : .failed
        }
        close(descriptor)
        throw .failed
    }
}

/// One observer on the Darwin centre. The centre is handed no object, only the watch's number as
/// its observer, which a delivery looks up in `DarwinWatches`: a delivery racing `end` finds
/// nothing, and never touches memory `end` let go. The centre is called with no lock held that a
/// delivery takes, so removing the observer cannot wait on a delivery that waits on it.
private final class DarwinWatch: HomeRequestWatch {
    private let name: String
    private let number: Int

    init(name: String, asked: @escaping @Sendable () -> Void) {
        self.name = name
        number = DarwinWatches.add(asked)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), UnsafeRawPointer(bitPattern: number),
            { _, observer, _, _, _ in DarwinWatches.asked(Int(bitPattern: observer)) },
            name as CFString, nil, .deliverImmediately)
    }

    func end() {
        guard DarwinWatches.remove(number) else { return }
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), UnsafeRawPointer(bitPattern: number),
            CFNotificationName(name as CFString), nil)
    }
}

/// The watches on, by number: what the centre's deliveries call.
private enum DarwinWatches {
    private struct Registry {
        /// Numbers start at 1: the centre takes no null observer.
        var next = 0
        var asked: [Int: @Sendable () -> Void] = [:]
    }

    private static let registry = Mutex(Registry())

    static func add(_ asked: @escaping @Sendable () -> Void) -> Int {
        registry.withLock { registry in
            registry.next = registry.next == Int.max ? 1 : registry.next + 1
            registry.asked[registry.next] = asked
            return registry.next
        }
    }

    /// Whether the watch was on.
    static func remove(_ number: Int) -> Bool {
        registry.withLock { $0.asked.removeValue(forKey: number) != nil }
    }

    /// Calls the watch's `asked`, outside the lock, when it is still on.
    static func asked(_ number: Int) {
        registry.withLock { $0.asked[number] }?()
    }
}
