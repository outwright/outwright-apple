// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

/// The phone's own log of failures outside the engine (`app.log`).
@Suite struct PhoneLogScenarioTests {
    @Test(.scenario) func theLogOfFailures() async throws {
        let folder = PhoneLogFolder(limit: 6 << 10)
        defer { folder.remove() }

        try await step("each failure is one record with its place, cause and time; a cause stays on one short line") {
            folder.log.note("push.open", "noHome")
            folder.log.note("refresh.submit", "BGTaskSchedulerErrorDomain 1")
            let entries = folder.entries()
            #expect(entries.map { $0?.place } == ["push.open", "refresh.submit"])
            #expect(entries.map { $0?.cause } == ["noHome", "BGTaskSchedulerErrorDomain 1"])
            let time = try #require(entries.first??.time)
            #expect((try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(time)) != nil)

            folder.log.note("push.open", "start: one\ntwo\r\n")
            folder.log.note("push.open", String(repeating: "x", count: 10_000))
            let all = folder.entries()
            #expect(all.count == 4 && all.allSatisfy { $0 != nil })
            #expect((all.last??.cause.count ?? .max) <= 256)
        }

        try await step("an error's cause is its code or kind, never its words for a person") {
            #expect(PhoneLog.cause(ClientError.engine(code: "server_failed", message: "bo@example.org", payload: nil)) == "server_failed")
            #expect(PhoneLog.cause(ClientError.closed) == "closed")
            #expect(PhoneLog.cause(EngineHostError.running) == "running")
            #expect(PhoneLog.cause(NSError(domain: "UNErrorDomain", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "bo@example.org"
            ])) == "UNErrorDomain 1")
        }

        try await step("the log turns over past its limit, the newest lines kept and the files small") {
            for number in 0..<200 { folder.log.note("place", "cause \(number)") }
            let current = folder.entries()
            let older = folder.entries(PhoneLog.turnedOverName)
            #expect(!current.isEmpty && !older.isEmpty)
            #expect(current.last??.cause == "cause 199")
            #expect((current + older).allSatisfy { $0 != nil })
            for name in [PhoneLog.fileName, PhoneLog.turnedOverName] {
                let size = try FileManager.default.attributesOfItem(atPath: folder.home.appending(path: name).path)[.size]
                #expect(((size as? Int) ?? .max) <= 6 << 10)
            }
            #expect(current.count + older.count < 204)
        }

        try await step("a held lock drops the line without waiting, and lines are written again when it is free") {
            let held = PhoneLogFolder()
            defer { held.remove() }
            try FileManager.default.createDirectory(at: held.home, withIntermediateDirectories: true)
            let holder = open(held.home.appending(path: PhoneLog.lockName).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            try #require(holder >= 0)
            try #require(flock(holder, LOCK_EX) == 0)
            var isHeld = true
            defer { if isHeld { close(holder) } }
            let pauses = Mutex(0)
            let log = PhoneLog(home: held.home, pause: { pauses.withLock { $0 += 1 } })
            let noted = Mutex(false)
            Thread.detachNewThread {
                log.note("place", "while held")
                noted.withLock { $0 = true }
            }
            try await waitUntilAsync("the note returned while the lock is held") { noted.withLock { $0 } }
            #expect(held.entries().isEmpty)
            #expect(pauses.withLock { $0 } > 0)
            close(holder)
            isHeld = false
            log.note("place", "after")
            #expect(held.entries().map { $0?.cause } == ["after"])
        }

        try await step("two writers on one home, past a turnover, keep every line whole and counted") {
            let shared = PhoneLogFolder(limit: 6 << 10)
            defer { shared.remove() }
            let other = PhoneLog(home: shared.home, limit: 6 << 10)
            let gate = TestGate()
            let perWriter = 40
            await withTaskGroup(of: Void.self) { group in
                for (writer, log) in [("app", shared.log), ("extension", other)] {
                    for number in 0..<perWriter {
                        group.addTask {
                            await gate.wait()
                            log.note("place", "\(writer) \(number)")
                        }
                    }
                }
                gate.open()
            }
            let lines = shared.entries(PhoneLog.turnedOverName) + shared.entries()
            #expect(!shared.entries(PhoneLog.turnedOverName).isEmpty, "the writers went past a turnover")
            #expect(lines.allSatisfy { $0 != nil })
            #expect(lines.count == 2 * perWriter)
            #expect(Set(lines.compactMap { $0?.cause }).count == 2 * perWriter)
        }
    }
}
