// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient
import Testing

/// The engine's work across every account, summed up for the status line.
@Suite struct WorkSummaryTests {
    private func summary(_ accounts: [String: [EngineWork]]) -> WorkSummary? {
        WorkSummary(accounts.map { AccountActivity(account: $0.key, work: $0.value) })
    }

    @Test func noWorkIsNoSummary() {
        #expect(summary([:]) == nil)
        #expect(summary(["a1": [], "a2": []]) == nil)
    }

    /// Work with no known total is checking, its bar without a fill.
    @Test func workWithoutTotalsIsChecking() {
        let found = summary(["a1": [EngineWork(kind: .sync, folder: "f1")], "a2": [EngineWork(kind: .search)]])
        #expect(found?.state == .checking)
        #expect(found?.fraction == nil)
    }

    /// Pieces with totals, in every account, are summed into one count and one fraction.
    @Test func totalsAreSummedAcrossAccounts() {
        let found = summary([
            "a1": [EngineWork(kind: .fetchAhead, done: 100, total: 3000), EngineWork(kind: .sync, folder: "f1")],
            "a2": [EngineWork(kind: .sync, done: 20, total: 400)]
        ])
        #expect(found?.state == .downloading(done: 120, total: 3400))
        #expect(found?.fraction == 120.0 / 3400.0)
    }

    /// A count past its total, from a hostile engine, counts as the total; huge totals don't overflow.
    @Test func countsAreHeldInBounds() {
        let over = summary(["a1": [EngineWork(kind: .fetchAhead, done: 50, total: 10)]])
        #expect(over?.state == .downloading(done: 10, total: 10))
        #expect(over?.fraction == 1)
        let huge = summary([
            "a1": [EngineWork(kind: .fetchAhead, done: .max, total: .max)],
            "a2": [EngineWork(kind: .fetchAhead, done: .max, total: .max)]
        ])
        #expect(huge?.fraction == 1)
    }

    /// The owner's changes on their way are counted apart from the mail coming in.
    @Test func onlyTheQueueIsSending() {
        let found = summary(["a1": [EngineWork(kind: .queue, done: 1, total: 4)]])
        #expect(found?.state == .sending)
        #expect(found?.fraction == 0.25)
        let both = summary(["a1": [EngineWork(kind: .queue, done: 1, total: 4), EngineWork(kind: .sync, folder: "f1")]])
        #expect(both?.state == .checking)
    }

    /// A wait for the owner to sign in is named before any other: it is the owner's to end.
    @Test func aWaitForASignInIsNamedFirst() {
        let found = summary([
            "a1": [EngineWork(kind: .watch, waiting: .signIn)],
            "a2": [EngineWork(kind: .watch, waiting: .network)]
        ])
        #expect(found?.state == .waiting(.signIn))
    }

    /// When every piece waits, the line says on what, the network before the rest.
    @Test func everyPieceWaitingSaysOnWhat() {
        let found = summary([
            "a1": [EngineWork(kind: .fetchAhead, done: 1, total: 9, waiting: .server)],
            "a2": [EngineWork(kind: .watch, waiting: .network)]
        ])
        #expect(found?.state == .waiting(.network))
        let one = summary(["a1": [EngineWork(kind: .search, waiting: .server)]])
        #expect(one?.state == .waiting(.server))
        let some = summary(["a1": [EngineWork(kind: .search, waiting: .server), EngineWork(kind: .sync)]])
        #expect(some?.state == .checking)
    }

    /// Work the owner's settings hold off is their choice, not work: it never keeps the line up.
    @Test func workHeldBySettingsIsNotShown() {
        #expect(summary(["a1": [EngineWork(kind: .fetchAhead, waiting: .setting)]]) == nil)
        let found = summary(["a1": [EngineWork(kind: .fetchAhead, waiting: .setting), EngineWork(kind: .sync)]])
        #expect(found?.state == .checking)
    }

    /// A piece waiting is not downloading: while other work runs, its count leaves the line, so it
    /// never shows "0 of 100" for mail that is not coming.
    @Test func aWaitingPieceIsNotCountedAsDownloading() {
        let found = summary(["a1": [
            EngineWork(kind: .fetchAhead, done: 0, total: 100, waiting: .server),
            EngineWork(kind: .sync, folder: "f2")
        ]])
        #expect(found?.state == .checking)
        #expect(found?.fraction == nil)
        let sending = summary(["a1": [
            EngineWork(kind: .fetchAhead, done: 0, total: 100, waiting: .server),
            EngineWork(kind: .queue, done: 1, total: 2)
        ]])
        #expect(sending?.state == .sending)
    }

    /// Work waiting its turn for one of the account's connections is work under way: the line shows
    /// the downloads, never a wait for a connection.
    @Test func aPieceWaitingForAConnectionIsShownAsItsWork() {
        let alone = summary(["a1": [EngineWork(kind: .fetchAhead, done: 120, total: 3_788, waiting: .connection)]])
        #expect(alone?.state == .downloading(done: 120, total: 3_788))
        let beside = summary(["a1": [
            EngineWork(kind: .fetchAhead, done: 20, total: 100, waiting: .connection),
            EngineWork(kind: .sync, folder: "f2", waiting: .connection)
        ]])
        #expect(beside?.state == .downloading(done: 20, total: 100))
        let checking = summary(["a1": [EngineWork(kind: .sync, folder: "f2", waiting: .connection)]])
        #expect(checking?.state == .checking)
    }
}
