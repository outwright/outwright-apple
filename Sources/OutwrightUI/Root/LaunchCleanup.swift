// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// What an earlier run left behind (the attachment copies Quick Look showed, possibly decrypted; a
/// setup's files), removed at launch off the main actor, so the first frame waits for no file work.
/// Only what was made before this launch goes: a file this run writes meanwhile (an attachment opened
/// at once, a setup file shown) stays. Documents/Inbox is left alone: on a cold launch iOS puts the
/// file the app opens for there before its URL arrives (`SetupModel.sweepHandedOver`).
public enum LaunchCleanup {
    /// The folders a test cleans up instead of the app's own.
    @TaskLocal static var folders: [URL]?

    /// The most entries of one folder looked at in one launch.
    static let entriesAtOnce = 10_000

    /// Starts the clean-up in the background; the phone and the Mac call it once at launch.
    @discardableResult
    public static func start() -> Task<Void, Never> {
        let launch = Date()
        let folders = folders ?? [AttachmentFiles.folder, SetupModel.temporaryFolder]
        return start { removeEntries(of: folders, before: launch) }
    }

    static func start(_ work: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        Task.detached(priority: .utility) { work() }
    }

    /// Removes each entry of `folders` made before `launch`.
    static func removeEntries(of folders: [URL], before launch: Date) {
        let manager = FileManager.default
        for folder in folders {
            guard let entries = try? manager.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.creationDateKey], options: [])
            else { continue }
            for entry in entries.prefix(entriesAtOnce) {
                guard let made = try? entry.resourceValues(forKeys: [.creationDateKey]).creationDate, made < launch
                else { continue }
                try? manager.removeItem(at: entry)
            }
        }
    }
}
