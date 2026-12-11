// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClientFakes

/// Returns once the main run loop has gone to wait once since the call: the work queued on the main
/// thread before it has run, and so has what AppKit, SwiftUI and WebKit hold for that moment (a
/// layout, a view update, a web view's change of focus sent on to its page). An observer ordered
/// after every other one that runs then marks it.
@MainActor func runLoopTurned() async throws {
    let turned = Turned()
    guard
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max, { _, _ in
                MainActor.assumeIsolated { turned.value = true }
            })
    else { throw NoObserver() }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    defer { CFRunLoopObserverInvalidate(observer) }
    try await waitUntil("the main run loop turned") { turned.value }
}

private struct NoObserver: Error {}

@MainActor private final class Turned {
    var value = false
}
