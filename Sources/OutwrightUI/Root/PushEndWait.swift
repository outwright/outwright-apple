// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

/// A wait for one account's push switch to end, which the `push` broadcast ends.
@MainActor
final class PushEndWait {
    private var state: PushState?
    private var continuation: CheckedContinuation<PushState, Never>?

    func end(_ ended: PushState) {
        guard state == nil else { return }
        state = ended
        continuation?.resume(returning: ended)
        continuation = nil
    }

    /// How the switch ended.
    func value() async -> PushState {
        if let state { return state }
        return await withCheckedContinuation { continuation = $0 }
    }
}
