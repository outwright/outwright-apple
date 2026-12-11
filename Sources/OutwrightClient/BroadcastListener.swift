// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// A listener to the broadcasts: its stream, how many events wait in it as last seen, and where its
/// overflow marker waits (from the front), while one does. Each yield says how much room is left, so
/// what the listener took meanwhile is known without asking it.
struct BroadcastListener {
    let continuation: AsyncStream<EngineEvent>.Continuation
    var waiting = 0
    var marker: Int?

    init(continuation: AsyncStream<EngineEvent>.Continuation) {
        self.continuation = continuation
    }

    /// Hands the event on; when that loses the oldest, the listener is told after it, unless a marker
    /// telling it so still waits to be taken.
    mutating func yield(_ event: EngineEvent) {
        guard took(continuation.yield(event)) else { return }
        guard marker == nil else { return }
        _ = took(continuation.yield(.overflowed))
        marker = max(waiting - 1, 0)
    }

    /// Follows one yield: what was taken since moves the marker up, a loss takes the oldest. Whether
    /// the oldest was lost.
    private mutating func took(_ result: AsyncStream<EngineEvent>.Continuation.YieldResult) -> Bool {
        switch result {
        case .enqueued(let remaining):
            let now = max(EngineClient.broadcastBuffer - remaining, 0)
            let taken = max(waiting + 1 - now, 0)
            waiting = now
            moveMarker(by: taken)
            return false
        case .dropped:
            waiting = EngineClient.broadcastBuffer
            moveMarker(by: 1)
            return true
        case .terminated:
            return false
        @unknown default:
            return false
        }
    }

    private mutating func moveMarker(by taken: Int) {
        guard let position = marker else { return }
        let (left, overflow) = position.subtractingReportingOverflow(taken)
        marker = overflow || left < 0 ? nil : left
    }
}

/// The engine's catalog, as far as a client reads it: each command's params by name.
struct Catalog: Decodable, Sendable {
    let commands: [CatalogCommand]
}

struct CatalogCommand: Decodable, Sendable {
    let name: String
    let params: [CatalogParam]?
}

struct CatalogParam: Decodable, Sendable {
    let name: String
}
