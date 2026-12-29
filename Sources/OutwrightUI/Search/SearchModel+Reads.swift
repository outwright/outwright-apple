// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

extension SearchModel {
    /// A read of the search on the engine: what it found; nil when it failed.
    func searched<Item: Sendable>(
        _ body: @Sendable (EngineClient) async throws(ClientError) -> [Item]
    ) async -> [Item]? {
        switch await app.onEngineResult(body) {
        case .success(let found): found
        case .failure: nil
        }
    }
}
