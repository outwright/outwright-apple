// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import CoreFoundation
import Foundation
import Synchronization

/// The app asking the notification extension for the engine's home (#310): the app, coming to the
/// front or starting, finds the home held and asks; the extension, at work on a push, closes its
/// one-shot engine at once and delivers what it has, so the owner never waits for its fetch.
public protocol HomeRequests: Sendable {
    /// Asks whoever holds the home to let it go.
    func ask()
    /// Calls `asked` each time the home is asked for, until the watch returned is ended.
    func watch(_ asked: @escaping @Sendable () -> Void) -> any HomeRequestWatch
}

/// A watch on the home's requests; `end` stops it, once.
public protocol HomeRequestWatch: Sendable {
    func end()
}

/// No one to ask, and nothing asked: a build or a test without an app group.
public struct NoHomeRequests: HomeRequests {
    public init() {}
    public func ask() {}
    public func watch(_ asked: @escaping @Sendable () -> Void) -> any HomeRequestWatch { NoWatch() }

    private struct NoWatch: HomeRequestWatch {
        func end() {}
    }
}

/// The home's requests as a Darwin notification named under the app group, which crosses from the
/// app to its extension; it carries nothing but its name.
public struct DarwinHomeRequests: HomeRequests {
    private let name: String

    public init(appGroup: String) {
        name = appGroup + ".engine.home-asked"
    }

    public func ask() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }

    public func watch(_ asked: @escaping @Sendable () -> Void) -> any HomeRequestWatch {
        DarwinWatch(name: name, asked: asked)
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
