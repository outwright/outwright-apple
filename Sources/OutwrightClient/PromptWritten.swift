// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Synchronization

/// Whether a command a call ran reached the engine: its prompt was written (#240). A connection
/// that closed after that (`ClientError.closed`) may have left the command done, as one not
/// answered may; one that closed before it did nothing.
public final class PromptWritten: Sendable {
    private let written = Mutex(false)

    public init() {}

    public var value: Bool { written.withLock { $0 } }

    func set(_ value: Bool) { written.withLock { $0 = value } }
}

extension EngineClient {
    /// What the calls in a task mark once their command is written (`writing`).
    @TaskLocal static var promptWritten: PromptWritten?

    /// Runs `body`, a write of the owner's (a message, an event, a contact): how it ended, and
    /// whether a failure leaves it unconfirmed, so it is not made again: not answered, or the
    /// connection closed after its command was written.
    public static func writing<Answer>(
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws(ClientError) -> Answer
    ) async -> (result: Result<Answer, ClientError>, unconfirmed: Bool) {
        let written = PromptWritten()
        let result = await $promptWritten.withValue(written) { () async -> Result<Answer, ClientError> in
            do throws(ClientError) {
                return .success(try await body())
            } catch {
                return .failure(error)
            }
        }
        guard case .failure(let error) = result else { return (result, false) }
        return (result, error == .notAnswered || (error == .closed && written.value))
    }
}
