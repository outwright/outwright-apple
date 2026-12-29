// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// The engine suspended, as the Go engine is while the app is in the background.
extension ScriptedEngine {
    /// Holds every command from now on until `resume()`, as a suspended engine does.
    /// A suspension the test never ends is let go when `waitLimit` has passed, with the failure
    /// recorded: the calls waiting on it end and the test fails, it does not hang.
    public func suspend() {
        suspended = true
        suspensionGuard?.cancel()
        suspensionGuard = Task { [weak self] in
            try? await Task.sleep(for: waitLimit)
            guard !Task.isCancelled else { return }
            await self?.abandonSuspension()
        }
    }

    /// Runs the commands held while suspended, in the order they came.
    public func resume() async {
        suspensionGuard?.cancel()
        suspensionGuard = nil
        suspended = false
        while !suspended, !held.isEmpty {
            await handle(held.removeFirst())
        }
    }

    private func abandonSuspension() async {
        guard suspended else { return }
        reportRanOut(WaitRanOut(what: "the suspended engine resumed", fileID: #fileID, line: #line))
        await resume()
    }

    /// Whether a line is a command or a settings request (what a suspension holds).
    static func isCommand(_ line: Data) -> Bool {
        (try? JSONDecoder().decode(JSONValue.self, from: line))?["method"]?.string == "session/prompt"
    }
}
