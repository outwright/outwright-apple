// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

/// A fault on our side the engine found (the `fault` broadcast): `kind` names it, `detail` is its
/// facts (a status, a code, the provider's error text), never an address or a secret.
public struct FaultBroadcast: Sendable, Equatable {
    public let kind: String
    public let detail: String

    /// The longest kind and detail kept, in characters: the broadcast is read as hostile input.
    public static let longestKind = 100
    public static let longestDetail = 1_000

    public init(kind: String, detail: String) {
        self.kind = kind
        self.detail = detail
    }
}

extension EngineEvent {
    /// The fault a `fault` broadcast tells of; nil for any other event, or one without a kind. Both
    /// fields are cut to their limits.
    public var faultBroadcast: FaultBroadcast? {
        guard type == "fault", let kind = payload?["kind"]?.string, !kind.isEmpty else { return nil }
        let detail = payload?["detail"]?.string ?? ""
        return FaultBroadcast(
            kind: String(kind.prefix(FaultBroadcast.longestKind)),
            detail: String(detail.prefix(FaultBroadcast.longestDetail)))
    }
}
