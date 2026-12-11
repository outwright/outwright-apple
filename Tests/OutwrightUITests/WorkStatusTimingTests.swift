// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// When the status line shows: only work that lasts a moment, and it stays a moment after the work
/// ends, so it doesn't flicker.
@Suite struct WorkStatusTimingTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)
    private let checking = WorkSummary([AccountActivity(account: "a1", work: [EngineWork(kind: .sync)])])
    private let waiting = WorkSummary([
        AccountActivity(account: "a1", work: [EngineWork(kind: .sync, waiting: .network)])
    ])

    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    @Test func shortWorkNeverShows() {
        var timing = WorkStatusTiming()
        let due = timing.update(checking, at: at(0))
        #expect(timing.shown == nil)
        #expect(due == at(WorkStatusTiming.showAfter))
        _ = timing.update(nil, at: at(0.5))
        #expect(timing.shown == nil)
        _ = timing.tick(at: at(5))
        #expect(timing.shown == nil)
    }

    @Test func workThatLastsShowsAndFollowsTheWork() {
        var timing = WorkStatusTiming()
        _ = timing.update(checking, at: at(0))
        #expect(timing.tick(at: at(WorkStatusTiming.showAfter)) == nil)
        #expect(timing.shown == checking)
        _ = timing.update(waiting, at: at(2))
        #expect(timing.shown == waiting)
    }

    /// Once shown, the line stays a moment after the work ends, then goes.
    @Test func stillShownBrieflyAfterTheWorkEnds() {
        var timing = WorkStatusTiming()
        _ = timing.update(checking, at: at(0))
        _ = timing.tick(at: at(2))
        let due = timing.update(nil, at: at(3))
        #expect(timing.shown == checking)
        #expect(due == at(3 + WorkStatusTiming.keepFor))
        #expect(timing.tick(at: at(3 + WorkStatusTiming.keepFor)) == nil)
        #expect(timing.shown == nil)
    }

    /// Pieces of work one after another with a short gap between are one stretch of work: they show
    /// once it has lasted, and the line doesn't drop in the gaps.
    @Test func shortGapsJoinTheWork() {
        var timing = WorkStatusTiming()
        _ = timing.update(checking, at: at(0))
        _ = timing.update(nil, at: at(0.6))
        _ = timing.update(checking, at: at(0.8))
        _ = timing.tick(at: at(WorkStatusTiming.showAfter))
        #expect(timing.shown == checking)
        _ = timing.update(nil, at: at(2))
        _ = timing.update(waiting, at: at(2.2))
        _ = timing.tick(at: at(2 + WorkStatusTiming.keepFor))
        #expect(timing.shown == waiting)
    }

    /// Work that starts again after a long rest waits its moment again before it shows.
    @Test func workAfterARestWaitsAgain() {
        var timing = WorkStatusTiming()
        _ = timing.update(checking, at: at(0))
        _ = timing.update(nil, at: at(0.5))
        _ = timing.tick(at: at(10))
        _ = timing.update(checking, at: at(10))
        #expect(timing.shown == nil)
        _ = timing.tick(at: at(10 + WorkStatusTiming.showAfter))
        #expect(timing.shown == checking)
    }
}
