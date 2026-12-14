// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation

/// Why a platform service refused, in words with no secret in them.
public struct PlatformError: LocalizedError, Sendable, Equatable {
    public let text: String

    public init(text: String) {
        self.text = text
    }

    public var errorDescription: String? { text }
}

/// An async call waited for on this (non-main) thread, `limit` at most: the engine calls the
/// platform's services from its own threads and waits for their answer; `timeout` when it does not come.
func waited<T: Sendable>(
    within limit: Duration, timeout: PlatformError = PlatformError(text: "no answer"),
    _ body: @escaping @Sendable () async throws(PlatformError) -> T
) -> Result<T, PlatformError> {
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var outcome: Result<T, PlatformError> = .failure(timeout)
    Task.detached {
        do throws(PlatformError) {
            outcome = .success(try await body())
        } catch {
            outcome = .failure(error)
        }
        done.signal()
    }
    let (seconds, attoseconds) = limit.components
    let deadline = DispatchTime.now() + Double(seconds) + Double(attoseconds) / 1e18
    guard done.wait(timeout: deadline) == .success else { return .failure(timeout) }
    return outcome
}
