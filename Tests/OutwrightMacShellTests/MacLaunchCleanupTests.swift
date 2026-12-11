// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import AppKit
import Foundation
import OutwrightClientFakes
import Testing

@testable import OutwrightMacShell
@testable import OutwrightUI

/// The Mac app at launch removes what an earlier run left (attachment copies Quick Look showed, a
/// setup's files), as the phone's does.
@MainActor @Suite struct MacLaunchCleanupTests {
    /// Kept for the run: the quit event's handler is the delegate, which the event manager does not hold.
    private static let delegate = MacAppDelegate()

    @Test func testMacLaunchRemovesLeftovers() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data([1]).write(to: old.appendingPathComponent("earlier.pdf"))
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: old.path)
        LaunchCleanup.$folders.withValue([folder]) {
            Self.delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        }
        try await waitUntil("the leftovers removed") { !FileManager.default.fileExists(atPath: old.path) }
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }
}
