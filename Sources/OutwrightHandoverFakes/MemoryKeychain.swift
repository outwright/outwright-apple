// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
public import OutwrightHandover
import Synchronization

/// A keychain in memory, for tests; `isLocked` answers as a phone before its first
/// unlock does.
public final class MemoryKeychain: OldKeychain {
    private let items = Mutex<[String: Data]>([:])
    private let locked = Mutex(false)

    public init() {}

    public var isLocked: Bool {
        get { locked.withLock { $0 } }
        set { locked.withLock { $0 = newValue } }
    }

    public func set(_ data: Data, service: String, account: String) {
        items.withLock { $0[service + "\u{0}" + account] = data }
    }

    /// Every item's service and account.
    public var keys: [(service: String, account: String)] {
        items.withLock { $0.keys.sorted() }.compactMap { key in
            let parts = key.split(separator: "\u{0}", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            return (String(parts[0]), String(parts[1]))
        }
    }

    public func item(service: String, account: String) throws(HandoverError) -> Data? {
        if isLocked { throw .locked }
        return items.withLock { $0[service + "\u{0}" + account] }
    }

    public func removeAll(service: String, except: Set<String>, keepingPrefixes: [String]) throws(HandoverError) {
        if isLocked { throw .locked }
        items.withLock { items in
            for key in items.keys {
                let parts = key.split(separator: "\u{0}", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, parts[0] == service, !except.contains(String(parts[1])),
                    !keepingPrefixes.contains(where: String(parts[1]).hasPrefix)
                else { continue }
                items[key] = nil
            }
        }
    }
}
