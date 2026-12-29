// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

/// The engine's `fault` broadcast as the app reads it: a kind and its facts, cut to their limits.
@Suite struct FaultBroadcastScenarioTests {
    private func event(_ json: String) throws -> EngineEvent {
        try JSONDecoder().decode(EngineEvent.self, from: Data(json.utf8))
    }

    @Test func aFaultBroadcastReadsWithItsKindAndFacts() throws {
        #expect(EngineEvent.broadcastTypes.contains("fault"))
        let fault = try event(#"{"protocol":1,"type":"fault","payload":{"kind":"push.relay.refused","detail":"HTTP 403"}}"#)
        #expect(fault.faultBroadcast == FaultBroadcast(kind: "push.relay.refused", detail: "HTTP 403"))
        let bare = try event(#"{"protocol":1,"type":"fault","payload":{"kind":"graph.request"}}"#)
        #expect(bare.faultBroadcast == FaultBroadcast(kind: "graph.request", detail: ""))
        let noKind = try event(#"{"protocol":1,"type":"fault","payload":{"detail":"x"}}"#)
        #expect(noKind.faultBroadcast == nil)
        let other = try event(#"{"protocol":1,"type":"mail","payload":{"kind":"k"}}"#)
        #expect(other.faultBroadcast == nil)
        let long = String(repeating: "é", count: 5_000)
        let huge = try event(#"{"protocol":1,"type":"fault","payload":{"kind":"\#(long)","detail":"\#(long)"}}"#)
        #expect(huge.faultBroadcast?.kind.count == FaultBroadcast.longestKind)
        #expect(huge.faultBroadcast?.detail.count == FaultBroadcast.longestDetail)
    }
}
