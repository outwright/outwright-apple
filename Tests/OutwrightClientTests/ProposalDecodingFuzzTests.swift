// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

/// An event's and an invitation's proposals of a new time carry someone's text: whatever the
/// engine's answer holds there, reading it never traps, and a proposal read keeps its note bounded.
@Suite struct ProposalDecodingFuzzTests {
    private static func randomText(_ rng: inout SystemRandomNumberGenerator) -> String {
        let pieces = ["2026-11-20", "2026-11-20T09:00:00Z", "", "x", "\u{0}", "\n", "é", "👩‍👩‍👧", "9999-99-99",
                      "2026-02-30", "-1", "1e400", String(repeating: "a", count: 3_000)]
        return (0..<Int.random(in: 0...3, using: &rng)).map { _ in
            pieces.randomElement(using: &rng) ?? ""
        }.joined()
    }

    private static func randomValue(_ rng: inout SystemRandomNumberGenerator, depth: Int = 0) -> Any {
        switch Int.random(in: 0...5, using: &rng) {
        case 0: return randomText(&rng)
        case 1: return Int.random(in: Int.min...Int.max, using: &rng)
        case 2: return Bool.random(using: &rng)
        case 3: return NSNull()
        case 4 where depth < 3: return (0..<Int.random(in: 0...3, using: &rng)).map { _ in randomProposal(&rng, depth + 1) }
        default: return randomProposal(&rng, depth + 1)
        }
    }

    private static func randomProposal(_ rng: inout SystemRandomNumberGenerator, _ depth: Int) -> Any {
        guard depth < 4 else { return randomText(&rng) }
        var proposal: [String: Any] = [:]
        for key in ["guest", "occurrence", "start", "end", "note", "declined"] where Bool.random(using: &rng) {
            proposal[key] = Bool.random(using: &rng) ? randomText(&rng) : randomValue(&rng, depth: depth + 1)
        }
        return proposal
    }

    @Test func arbitraryProposalsNeverTrap() throws {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<2_000 {
            let event: [String: Any] = [
                "id": "e1", "calendar": "k1", "start": "2026-11-20T09:00:00Z", "end": "2026-11-20T10:00:00Z",
                "proposals": Self.randomValue(&rng), "own_proposal": Self.randomValue(&rng),
                "can_propose": Self.randomValue(&rng), "can_forward": Self.randomValue(&rng)
            ]
            let invitation: [String: Any] = [
                "method": Bool.random(using: &rng) ? "counter" : Self.randomText(&rng), "shown": true,
                "proposal": Self.randomValue(&rng), "event": event
            ]
            let data = try JSONSerialization.data(withJSONObject: invitation)
            if let read = try? JSONDecoder().decode(MailInvitation.self, from: data) {
                #expect((read.proposal?.note.count ?? 0) <= 2_000)
                #expect(read.event?.proposals.allSatisfy { $0.note.count <= 2_000 } ?? true)
            }
            var bytes = data
            for _ in 0..<Int.random(in: 0...8, using: &rng) where !bytes.isEmpty {
                bytes[Int.random(in: 0..<bytes.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
            }
            _ = try? JSONDecoder().decode(MailInvitation.self, from: bytes)
            _ = try? JSONDecoder().decode(CalendarEventRow.self, from: bytes)
        }
    }
}
