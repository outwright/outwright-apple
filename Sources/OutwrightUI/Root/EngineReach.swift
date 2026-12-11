// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightClient

/// How a module of the build reaches the engine: every call runs on the app's client of the
/// moment, while the engine answers, so a module never holds a client that was replaced.
@MainActor
public struct EngineReach {
    weak var app: AppModel?

    /// Runs `body` on the engine while it answers; nil when it does not, or the call failed.
    @discardableResult
    public func run<Answer: Sendable>(
        _ body: @Sendable (EngineClient) async throws(ClientError) -> Answer
    ) async -> Answer? {
        await app?.onEngine(body)
    }

    /// Runs `body` on the engine and keeps its error; `.closed` when the engine does not answer.
    public func result<Answer: Sendable>(
        _ body: @Sendable (EngineClient) async throws(ClientError) -> Answer
    ) async -> Result<Answer, ClientError> {
        guard let app else { return .failure(.closed) }
        return await app.onEngineResult(body)
    }

    /// Counts each time the engine answers again (`AppModel.engineAnswers`): a view keyed on it
    /// loads again what it asked in vain.
    public var answers: Int {
        app?.engineAnswers ?? 0
    }

    /// The accounts as the engine last gave them.
    public var accounts: [EngineAccount] {
        app?.engineAccounts ?? []
    }

    /// The account's settings as the engine last gave them; nil before they were read.
    public func details(_ account: String) -> EngineAccountDetails? {
        app?.accountDetails[account]
    }
}
