// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import OutwrightClient

/// How a module of the build reaches the engine: every call runs on the app's client of the
/// moment, while the engine answers, so a module never holds a client that was replaced.
@MainActor
public struct EngineReach {
    weak var app: AppModel?

    /// Runs `body` on the engine once it answers; nil when the call failed or was cancelled.
    @discardableResult
    public func run<Answer: Sendable>(
        _ body: @Sendable (EngineClient) async throws(ClientError) -> Answer
    ) async -> Answer? {
        await app?.onEngine(body)
    }

    /// Runs `body` on the engine and keeps its error.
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

    /// Switches the account's push on, as the engine's `push` broadcast tells it ended: the engine keeps
    /// the wish at once (so nothing waits behind a renewal), carries it out when it can (a device
    /// token still to come included), and the answer is its end. A failure keeps its code.
    public func enablePush(account: String) async -> Result<Void, ClientError> {
        guard let app else { return .failure(.closed) }
        let wait = app.push.awaitPushEnd(account)
        let asked = await app.onEngineResult { client throws(ClientError) in
            try await client.enablePush(account: account, wait: false)
        }
        if case .failure(let error) = asked {
            app.push.pushEndWaits[account]?.removeAll { $0 === wait }
            return .failure(error)
        }
        switch await wait.value() {
        case .failed(let code): return .failure(.engine(code: code ?? "push_failed", message: "", payload: nil))
        default: return .success(())
        }
    }
}
