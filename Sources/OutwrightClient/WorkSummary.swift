// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// The engine's work across every account, summed up for the status line: what it is doing in one
/// state, and how far it has got when a total is known. Work the owner's settings hold off is their
/// choice, not work, and is left out.
public struct WorkSummary: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Work with no known total: checking for mail.
        case checking
        /// Messages coming in, summed over every piece with a total.
        case downloading(done: Int, total: Int)
        /// Only the owner's changes on their way to the servers.
        case sending
        /// Every piece waits; on this, the one that says most (the network first).
        case waiting(EngineWait)
    }

    public let state: State
    /// How far the work with a known total has got, from 0 to 1; nil when no total is known (the
    /// bar runs without a fill).
    public let fraction: Double?

    public init(state: State, fraction: Double?) {
        self.state = state
        self.fraction = fraction
    }

    /// The summary of the accounts' work; nil when none of it shows.
    public init?(_ activities: some Sequence<AccountActivity>) {
        let pieces = activities.flatMap(\.work).filter { $0.waiting != .setting }
        guard !pieces.isEmpty else { return nil }
        // Work waiting its turn for a connection is under way: the line shows it as its work.
        let running = pieces.filter { $0.shownWait == nil }
        guard !running.isEmpty else {
            let waits = pieces.compactMap(\.shownWait)
            let first = Self.waitOrder.first { waits.contains($0) } ?? waits.first ?? .server
            self.init(state: .waiting(first), fraction: nil)
            return
        }
        // Only work under way counts as coming in: a piece waiting brings nothing meanwhile.
        let incoming = running.filter { $0.kind != .queue && $0.total > 0 }
        if let sum = Self.sum(incoming) {
            let fraction = Self.fraction(sum.done, sum.total)
            self.init(state: .downloading(done: sum.done, total: sum.total), fraction: fraction)
        } else if running.allSatisfy({ $0.kind == .queue }) {
            let queue = Self.sum(pieces.filter { $0.kind == .queue && $0.total > 0 })
            self.init(state: .sending, fraction: queue.map { Self.fraction($0.done, $0.total) })
        } else {
            self.init(state: .checking, fraction: nil)
        }
    }

    /// Which wait the line names when several do: what the owner can act on first.
    private static let waitOrder: [EngineWait] = [.signIn, .network, .backoff, .server]

    /// The pieces' done and total, each done held at its total, summed without overflowing; nil for
    /// no piece.
    private static func sum(_ pieces: [EngineWork]) -> (done: Int, total: Int)? {
        guard !pieces.isEmpty else { return nil }
        return pieces.reduce((0, 0)) { sum, piece in
            (sum.0.addingClamped(min(piece.done, piece.total)), sum.1.addingClamped(piece.total))
        }
    }

    private static func fraction(_ done: Int, _ total: Int) -> Double {
        total > 0 ? min(1, Double(done) / Double(total)) : 0
    }
}
