// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Synchronization
import Testing

@testable import OutwrightClientFakes

/// The tests' one clock: a wait that runs out throws, naming the line that waited, so the test
/// stops there; a wait whose state comes returns.
@Suite struct WaitHelpersScenarioTests {
    @MainActor @Test(.scenario) func theWaitsThatRunOutAndThoseThatDont() async throws {
        try await step("waitUntil throws naming its line when it runs out, and returns once the state holds") {
            let start = ContinuousClock.now
            let line = #line + 2
            do {
                try await waitUntil(limit: .milliseconds(50), "a state that never comes", fileID: #fileID, line: line) { false }
                Issue.record("the wait returned although its state never came")
            } catch let ranOut as WaitRanOut {
                #expect(ranOut.line == line)
                #expect(ranOut.fileID == #fileID)
                #expect(ContinuousClock.now - start >= .milliseconds(50))
            }
            var looks = 0
            try await waitUntil(limit: .seconds(60), "the third look", fileID: #fileID, line: #line) {
                looks += 1
                return looks >= 3
            }
            #expect(looks == 3)
        }

        try await step("the async twin does the same") {
            await #expect(throws: WaitRanOut.self) {
                try await waitUntilAsync(limit: .milliseconds(50), "a state that never comes", fileID: #fileID, line: #line) { false }
            }
            let looks = Mutex(0)
            try await waitUntilAsync(limit: .seconds(60), "the third look", fileID: #fileID, line: #line) {
                looks.withLock { $0 += 1; return $0 >= 3 }
            }
            #expect(looks.withLock { $0 } == 3)
        }

        try await step("untilCancelled returns on cancel") {
            let cancelled = Mutex(false)
            let (running, signal) = AsyncStream.makeStream(of: Void.self)
            let task = Task {
                signal.yield()
                await untilCancelled()
                return cancelled.withLock { $0 }
            }
            for await _ in running { break }
            cancelled.withLock { $0 = true }
            task.cancel()
            try #expect(await finished(task, "untilCancelled").get(), "untilCancelled returned before its task was cancelled")
        }

        try await step("the limit honours OUTWRIGHT_TEST_WAIT") {
            #expect(limit(from: ["OUTWRIGHT_TEST_WAIT": "5s"]) == .seconds(5))
            #expect(limit(from: ["OUTWRIGHT_TEST_WAIT": "5"]) == .seconds(5))
            #expect(limit(from: [:]) == .seconds(60))
            #expect(limit(from: ["OUTWRIGHT_TEST_WAIT": "soon"]) == .seconds(60))
        }
    }
}
