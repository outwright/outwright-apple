// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Synchronization
import Testing

/// The step of a scenario that is running, so a wait that runs out names it.
public enum StepName {
    @TaskLocal public static var current: String?
}

/// A step of a scenario that failed: its name, where it began, and what it threw.
public struct StepFailed: Error, CustomStringConvertible {
    public let step: String
    public let underlying: any Error
    public let fileID: String
    public let line: Int

    public var description: String { "\(fileID):\(line): step \"\(step)\" failed: \(underlying)" }
}

/// What a step that recorded a failed check (not a throw) stops the scenario with.
public struct StepRecordedIssue: Error {}

/// Runs one named step of a scenario; a failure inside it is thrown naming the step, so the
/// steps after it do not pass on state it never built.
public func step(
    _ name: String, isolation: isolated (any Actor)? = #isolation, fileID: String = #fileID, line: Int = #line,
    _ body: () async throws -> Void
) async throws {
    let recorded = Mutex(false)
    do {
        // The matcher answers "not known", so every issue is still reported as a failure; it only notes that one came.
        try await withKnownIssue(isIntermittent: true, isolation: isolation, {
            try await StepName.$current.withValue(name) { try await body() }
        }, matching: { _ in
            recorded.withLock { $0 = true }
            return false
        })
        if recorded.withLock({ $0 }) { throw StepRecordedIssue() }
    } catch let failed as StepFailed {
        throw failed
    } catch {
        throw StepFailed(step: name, underlying: error, fileID: fileID, line: line)
    }
}
