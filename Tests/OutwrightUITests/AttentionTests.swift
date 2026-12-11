// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// What needs the owner's attention is read when the app starts and when the engine says it changed,
/// never on a timer or at each sync: one read at a time, one more waiting behind it at most.
@MainActor @Suite struct AttentionTests {
    private func world() async throws -> (MailWorld, String) {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.note(id, area: "send", code: "smtp.rejected.554", retryable: false) }
        }
        return (world, anna)
    }

    private func reads(_ world: MailWorld) async -> Int {
        await world.commands("accounts.list").count
    }

    /// At start the attention is read from `accounts.list`, without the journal or the queue; then
    /// nothing is read while the engine tells nothing, a sync ending included.
    @Test func testNoTimerReadsAttention() async throws {
        let (world, anna) = try await world()
        try await world.until { await MainActor.run { !world.app.attention(for: anna).isEmpty } }
        #expect(world.app.attention(for: anna).map(\.id) == [AttentionItem.id(for: .notSent)])
        await world.app.settleAttention()
        let before = await reads(world)
        let details = await world.commands("accounts.get").count
        await world.engine.broadcast(
            "sync", .object(["account": .string(anna), "state": .string("syncing"), "pending": .number(0)]))
        await world.engine.broadcast(
            "sync", .object(["account": .string(anna), "state": .string("synced"), "pending": .number(0)]))
        // The sync's end taken, and what it started on the main actor begun: a look would be under way.
        try await waitUntil("the sync's end taken") { world.app.engineAccounts.first?.sync.state == .synced }
        try await runLoopTurned()
        await world.app.settleAttention()
        #expect(await reads(world) == before, "no read on a tick or a sync's end")
        #expect(await world.commands("accounts.get").count == details)
        #expect(await world.commands("diagnostics.journal").isEmpty)
        #expect(await world.commands("mail.pending").isEmpty)
    }

    /// The `attention` broadcast reads it again; many at once are one read in flight and one after.
    @Test func testAttentionFollowsItsBroadcast() async throws {
        let (world, anna) = try await world()
        try await world.until { await MainActor.run { !world.app.attention(for: anna).isEmpty } }
        await world.app.settleAttention()
        await world.mail.changeAccounts { $0.note(anna, area: "send") }
        let before = await reads(world)
        await world.engine.broadcast("attention", .object(["account": .string(anna)]))
        try await world.until { await MainActor.run { world.app.attention(for: anna).isEmpty } }
        #expect(world.app.attention(for: anna).isEmpty)
        await world.app.settleAttention()
        #expect(await reads(world) == before + 1)

        // The burst arrives while the first look's read is held, handed to the app in order: no
        // clock decides what overtakes what.
        let attention = try JSONDecoder().decode(EngineEvent.self, from: Data(
            #"{"protocol":1,"type":"attention","payload":{"account":"\#(anna)"}}"#.utf8))
        await world.mail.hold("accounts.list")
        let burst = await reads(world)
        world.app.engineBroadcast(attention)
        try await world.mail.whenHeld("accounts.list")
        for _ in 0..<4 { world.app.engineBroadcast(attention) }
        await world.mail.release("accounts.list")
        await world.app.settleAttention()
        #expect(await reads(world) - burst <= 2, "one in flight, one waiting")
    }

    /// Broadcasts lost (an `attention` among them, maybe): what needs attention is looked at again.
    @Test func lostBroadcastsLookAgainAtAttention() async throws {
        let (world, anna) = try await world()
        try await world.until { await MainActor.run { !world.app.attention(for: anna).isEmpty } }
        await world.app.settleAttention()
        await world.mail.changeAccounts { $0.note(anna, area: "send") }
        world.app.engineBroadcast(.overflowed)
        await world.app.settleAttention()
        #expect(world.app.attention(for: anna).isEmpty)
    }

    /// A daemon from before `accounts.list` carried attention says nothing of it: the app finds the
    /// failures as it did then, from the journal and the queue, so the banners still show.
    @Test func anOlderDaemonsFailuresStillShow() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts {
                $0.listsAttention = false
                $0.note(id, area: "send", code: "smtp.rejected.554", retryable: false)
            }
        }
        await world.app.settleAttention()
        #expect(world.app.attention(for: anna).map(\.id) == [AttentionItem.id(for: .notSent)])
        #expect(await !world.commands("diagnostics.journal").isEmpty)
    }

    /// Against a daemon that lists attention, the failures come from it alone: no journal is read.
    @Test func aDaemonThatListsAttentionIsTakenAtItsWord() async throws {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.note(id, area: "mail", code: "imap.net") }
        }
        await world.app.settleAttention()
        #expect(!world.app.attention(for: anna).isEmpty, "the engine's mail.failed")
        #expect(await world.commands("diagnostics.journal").isEmpty)
    }
}
