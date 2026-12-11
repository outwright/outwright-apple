// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Darwin
import Foundation
import OutwrightClientFakes

/// A file that is only written once the main actor sees it being read: a pipe whose writer is the
/// main actor. A read made on the main actor keeps that writer from ever running, so the file is
/// then written by a fallback once the tests' hang guard (`waitLimit`) runs out instead, and
/// `fedByMain` stays false: the fallback only ends a failing run, it decides nothing.
@MainActor final class SlowFile {
    let url: URL
    private let path: String
    private let content: Data
    private let fallback = Fallback()

    private final class Fallback: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        /// Whether either side has written.
        var isDone: Bool {
            lock.lock()
            defer { lock.unlock() }
            return done
        }

        /// Claims the writing; false when the other side has written already.
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    /// Whether the main actor wrote the file, while a reader elsewhere waited for it.
    private(set) var fedByMain = false

    init(_ content: Data) throws {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("slow-\(UUID().uuidString)").path
        url = URL(fileURLWithPath: path)
        self.content = content
        guard mkfifo(path, 0o600) == 0 else { throw CocoaError(.fileWriteUnknown) }
        let (path, content, fallback) = (path, content, fallback)
        // Off the main actor, which a read on it holds: the hang guard of a failing run.
        let seconds = Double(waitLimit.components.seconds) + Double(waitLimit.components.attoseconds) / 1e18
        // swiftlint:disable:next no_test_clock - the hang guard, at waitLimit, never what orders a test
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            guard fallback.claim(), let writer = FileHandle(forWritingAtPath: path) else { return }
            writer.write(content)
            try? writer.close()
        }
    }

    /// Writes the file from the main actor as soon as something opens it to read.
    func feed() async throws {
        var fd: Int32 = -1
        try await waitUntil("a reader opens the file") {
            fd = open(path, O_WRONLY | O_NONBLOCK)
            return fd >= 0 || fallback.isDone
        }
        guard fd >= 0 else { return }
        guard fallback.claim() else {
            close(fd)
            return
        }
        fedByMain = true
        let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        writer.write(content)
        try? writer.close()
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: path)
    }
}
