// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// One domain of the app's state (setup, the handover, push and notifications, usage, settings), a
/// model of its own that `AppModel` owns. It reaches the engine, the accounts and the other domains
/// only through `AppModel`, which it holds weakly: one outliving it does nothing.
@MainActor
protocol AppDomain: AnyObject {
    var app: AppModel? { get }
}

extension AppDomain {
    /// Runs `body` on the engine once it answers (`AppModel.onEngine`); nil when the call failed.
    @discardableResult
    func onEngine<Answer: Sendable>(
        _ body: @Sendable (EngineClient) async throws(ClientError) -> Answer
    ) async -> Answer? {
        await app?.onEngine(body)
    }

    /// Runs `body` on the engine and keeps its error (`AppModel.onEngineResult`); `.closed` when
    /// there is no app.
    func onEngineResult<Answer: Sendable>(
        _ body: @Sendable (EngineClient) async throws(ClientError) -> Answer
    ) async -> Result<Answer, ClientError> {
        guard let app else { return .failure(.closed) }
        return await app.onEngineResult(body)
    }
}
