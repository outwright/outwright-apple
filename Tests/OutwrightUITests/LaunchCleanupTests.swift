// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Synchronization
import Testing

@testable import OutwrightUI

/// The launch leaves the files of an earlier run to the background: the main actor, which draws the
/// first frame, does none of that work.
@Suite struct LaunchCleanupTests {
    @Test @MainActor func testLaunchDoesNoFileWorkBeforeTheFirstFrame() async {
        let onMain = Mutex<Bool?>(nil)
        await LaunchCleanup.start { onMain.withLock { $0 = Thread.isMainThread } }.value
        #expect(onMain.withLock { $0 } == false)
    }

    /// A folder with an entry made before the launch and one made after it.
    static func leftovers() throws -> (folder: URL, old: URL, new: URL, launch: Date) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)")
        let old = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data([1]).write(to: old.appendingPathComponent("earlier.pdf"))
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: old.path)
        let launch = Date()
        let new = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data([2]).write(to: new.appendingPathComponent("now.pdf"))
        return (folder, old, new, launch)
    }

    /// The clean-up removes what an earlier run left, never a file this run has written meanwhile
    /// (a picture opened, a setup file shown at once after launch).
    @Test func testCleanupKeepsWhatThisLaunchWrote() throws {
        let made = try Self.leftovers()
        defer { try? FileManager.default.removeItem(at: made.folder) }
        LaunchCleanup.removeEntries(of: [made.folder], before: made.launch)
        #expect(!FileManager.default.fileExists(atPath: made.old.path))
        #expect(FileManager.default.fileExists(atPath: made.new.appendingPathComponent("now.pdf").path))
    }
}
