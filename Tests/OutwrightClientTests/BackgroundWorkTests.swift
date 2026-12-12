// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization
import Testing

/// What the background work did with the one-shot engine: the accounts refreshed with their
/// deadlines, and how often it was closed.
private final class OneShotRecord: Sendable {
    let refreshed = Mutex<[(account: String, deadline: Date)]>([])
    let closed = Mutex(0)
    let opened = Mutex(0)

    func opening(_ engine: ScriptedEngine) -> OneShotOpening {
        opened.withLock { $0 += 1 }
        return .opened(OneShotEngine(
            connection: engine,
            refresh: { account, deadline in self.refreshed.withLock { $0.append((account, deadline)) } },
            close: { self.closed.withLock { $0 += 1 } }))
    }

    var accounts: [String] { refreshed.withLock { $0.map(\.account) } }
}

/// A one-shot engine whose refresh runs until it is interrupted (or its test ends, which opens
/// `stop` in `defer`): never until a time.
private final class SlowOneShot: Sendable {
    let interrupted = Mutex(false)
    let closed = Mutex(0)
    let refreshing = Mutex(false)
    let stop = TestGate()

    func opening(_ engine: ScriptedEngine) -> OneShotOpening {
        .opened(OneShotEngine(
            connection: engine,
            refresh: { _, _ in
                self.refreshing.withLock { $0 = true }
                await self.stop.wait()
            },
            close: { self.closed.withLock { $0 += 1 } },
            interrupt: {
                self.interrupted.withLock { $0 = true }
                self.stop.open()
            }))
    }
}

private func account(_ id: String, name: String = "", state: String? = "synced") -> JSONValue {
    var sync: [String: JSONValue] = ["pending": .number(0)]
    if let state { sync["state"] = .string(state) }
    return .object([
        "id": .string(id), "name": .string(name), "address": .string("\(id)@example.org"),
        "provider": .string("imap"), "sync": .object(sync)
    ])
}

private func notice(_ account: String, _ number: Int, focused: Bool = true) -> JSONValue {
    .object([
        "account": .string(account), "message": .string("m\(number)"),
        "from": .object(["name": .string("Bo"), "email": .string("bo@example.org")]),
        "subject": .string("Subject \(number)"), "protected": .bool(false), "focused": .bool(focused)
    ])
}

/// An engine with `accounts`, push on for `pushed`, and `notices` waiting per account.
private func engine(
    _ accounts: [JSONValue], pushed: Set<String> = [], notices: [String: [JSONValue]] = [:],
    pushStatusFails: Bool = false
) -> ScriptedEngine {
    ScriptedEngine { request, _ in
        switch request.command {
        case "accounts.list":
            return [ScriptedEngine.result(.object(["accounts": .array(accounts)]))]
        case "push.status":
            if pushStatusFails { return [ScriptedEngine.error("server_failed")] }
            let rows = accounts.compactMap { $0["id"]?.string }.map { id in
                JSONValue.object(["account": .string(id), "enabled": .bool(pushed.contains(id))])
            }
            return [ScriptedEngine.result(.object(["offered": .bool(true), "accounts": .array(rows)]))]
        case "mail.new_notices":
            let waiting = notices[request.params["account"] ?? ""] ?? []
            return [ScriptedEngine.result(.object(["notices": .array(waiting)]))]
        default:
            return [ScriptedEngine.result(.object([:]))]
        }
    }
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)

/// Background app refresh and the relay's wake, on the one-shot engine while the app's own is
/// suspended.
@Suite struct BackgroundWorkTests {
    /// iOS ending the refresh (its task cancelled) interrupts the account's refresh and closes the
    /// engine at once, not when the account's share of the time ends: an app suspended holding the
    /// store is killed (#247).
    @Test func aCancelledRefreshClosesTheEngineAtOnce() async throws {
        let scripted = engine([account("a1"), account("a2")])
        let slow = SlowOneShot()
        defer { slow.stop.open() }
        let refresh = Task {
            await BackgroundWork.refresh(
                open: { slow.opening(scripted) }, until: Date().addingTimeInterval(3600), focusedOnly: true,
                renewPush: false)
        }
        try await waitUntilAsync("the account refreshing") { slow.refreshing.withLock { $0 } }
        refresh.cancel()
        // It ends at once: the account's refresh interrupted, never waited out.
        _ = try await finished(refresh)
        #expect(slow.interrupted.withLock { $0 })
        #expect(slow.closed.withLock { $0 } == 1)
    }

    /// A refresh iOS ends before push was renewed says the renewal is still to be done, so it is
    /// asked again soon rather than counted as done.
    @Test func aCancelledRefreshLeavesPushToRenew() async throws {
        let scripted = engine([account("a1")])
        let slow = SlowOneShot()
        defer { slow.stop.open() }
        let refresh = Task {
            await BackgroundWork.refresh(
                open: { slow.opening(scripted) }, until: Date().addingTimeInterval(3600), focusedOnly: true,
                renewPush: true)
        }
        try await waitUntilAsync("the account refreshing") { slow.refreshing.withLock { $0 } }
        refresh.cancel()
        #expect(try await finished(refresh).get() == .donePushDeferred([]))
    }

    /// Every account is brought in step but one waiting for its owner to sign in again, which
    /// would only fail.
    @Test func everyAccountButOneWaitingForSignInIsRefreshed() async {
        let scripted = engine([account("a1"), account("a2", state: "sign_in_needed"), account("a3", state: nil)])
        let record = OneShotRecord()
        let outcome = await BackgroundWork.refresh(
            open: { record.opening(scripted) }, until: start.addingTimeInterval(25), focusedOnly: true,
            renewPush: false, now: { start })
        #expect(record.accounts == ["a1", "a3"])
        #expect(outcome == .done([]))
    }

    /// The accounts share the time, so the first cannot take it all, and some is kept back for the
    /// notices.
    @Test func theAccountsShareTheTime() async {
        let scripted = engine([account("a1"), account("a2")])
        let record = OneShotRecord()
        _ = await BackgroundWork.refresh(
            open: { record.opening(scripted) }, until: start.addingTimeInterval(22), focusedOnly: true,
            renewPush: false, now: { start })
        let deadlines = record.refreshed.withLock { $0.map(\.deadline) }
        #expect(deadlines == [start.addingTimeInterval(10), start.addingTimeInterval(20)])
    }

    /// New mail is announced for the accounts with push off; a pushed account's is left to its
    /// pushes (never claimed, so never notified twice); with Focused on only Focused mail.
    @Test func noticesAreClaimedForAccountsWithoutPush() async {
        let scripted = engine(
            [account("a1", name: "Anna"), account("a2", name: "Bo")], pushed: ["a1"],
            notices: ["a1": [notice("a1", 1)], "a2": [notice("a2", 2), notice("a2", 3, focused: false)]])
        let record = OneShotRecord()
        let outcome = await BackgroundWork.refresh(
            open: { record.opening(scripted) }, until: start.addingTimeInterval(25), focusedOnly: true,
            renewPush: false, now: { start })
        guard case .done(let batches) = outcome else {
            Issue.record("no notices: \(outcome)")
            return
        }
        #expect(batches.map(\.account) == ["a2"])
        #expect(batches.first?.name == "Bo")
        #expect(batches.first?.notices.map(\.message) == ["m2"])
        let claimed = await scripted.commands.filter { $0.command == "mail.new_notices" }.map { $0.params["account"] }
        #expect(claimed == ["a2"])
    }

    /// With Focused off the Other mail is announced too.
    @Test func withFocusedOffEveryNewMessageIsAnnounced() async {
        let scripted = engine([account("a2")], notices: ["a2": [notice("a2", 2), notice("a2", 3, focused: false)]])
        let record = OneShotRecord()
        let outcome = await BackgroundWork.refresh(
            open: { record.opening(scripted) }, until: start.addingTimeInterval(25), focusedOnly: false,
            renewPush: false, now: { start })
        guard case .done(let batches) = outcome else {
            Issue.record("no notices: \(outcome)")
            return
        }
        #expect(batches.first?.notices.map(\.message) == ["m2", "m3"])
    }

    /// Without knowing which accounts push, nothing is claimed: the mail waits for the next look
    /// rather than be notified twice.
    @Test func noPushStatusClaimsNothing() async {
        let scripted = engine([account("a2")], notices: ["a2": [notice("a2", 2)]], pushStatusFails: true)
        let record = OneShotRecord()
        let outcome = await BackgroundWork.refresh(
            open: { record.opening(scripted) }, until: start.addingTimeInterval(25), focusedOnly: true,
            renewPush: false, now: { start })
        #expect(outcome == .done([]))
        #expect(await scripted.commands.contains { $0.command == "mail.new_notices" } == false)
    }

    /// The app's engine (or the extension's) holds the home: nothing is refreshed and the engine
    /// that holds it posts what is new.
    @Test func aHeldHomeRefreshesNothing() async {
        let outcome = await BackgroundWork.refresh(
            open: { .held }, until: start.addingTimeInterval(25), focusedOnly: true, renewPush: true, now: { start })
        #expect(outcome == .held)
    }

    /// The one-shot engine is closed once the work is done, so the app holds no lock when iOS
    /// suspends it; push is renewed when due.
    @Test func theEngineClosesAfterTheWork() async {
        let scripted = engine([account("a1")])
        let record = OneShotRecord()
        _ = await BackgroundWork.refresh(
            open: { record.opening(scripted) }, until: start.addingTimeInterval(25), focusedOnly: true,
            renewPush: true, now: { start })
        #expect(record.closed.withLock { $0 } == 1)
        #expect(await scripted.commands.contains { $0.command == "push.renew" })
    }

    /// Push renewed within the last 12 hours is not renewed by a background refresh.
    @Test func pushNotDueIsNotRenewed() async {
        let scripted = engine([account("a1")])
        let record = OneShotRecord()
        _ = await BackgroundWork.refresh(
            open: { record.opening(scripted) }, until: start.addingTimeInterval(25), focusedOnly: true,
            renewPush: false, now: { start })
        #expect(await scripted.commands.contains { $0.command == "push.renew" } == false)
    }

    /// This launch's device token is the engine's first call, before any account is refreshed (mail
    /// that came without a push has push made again then) and before push is renewed; without one
    /// none is handed.
    @Test func refreshHandsTheTokenBeforeAnythingElse() async {
        let scripted = engine([account("a1")])
        let token = Data([0xAB, 0xCD])
        _ = await BackgroundWork.refresh(
            open: { OneShotRecord().opening(scripted) }, until: start.addingTimeInterval(25), focusedOnly: true,
            renewPush: true, token: token, now: { start })
        let commands = await scripted.commands
        let handed = commands.firstIndex { $0.command == "push.token" }
        let listed = commands.firstIndex { $0.command == "accounts.list" }
        #expect(handed.flatMap { first in listed.map { first < $0 } } == true)
        #expect(commands.first { $0.command == "push.token" }?.params["token"] == token.base64EncodedString())
        let without = engine([account("a1")])
        _ = await BackgroundWork.refresh(
            open: { OneShotRecord().opening(without) }, until: start.addingTimeInterval(25), focusedOnly: true,
            renewPush: true, token: nil, now: { start })
        #expect(await without.commands.contains { $0.command == "push.token" } == false)
    }

    /// A renewal that names a retry is not counted as made, in a refresh or a wake: the app renews
    /// again when it comes to the front, and learns when.
    @Test func aRenewalNamingARetryIsNotARenewal() async {
        let answer = JSONValue.object(["deferred": .bool(false), "retry_at": .string("2026-12-12T10:15:00Z")])
        let retrying = {
            ScriptedEngine { request, _ in
                switch request.command {
                case "push.renew": [ScriptedEngine.result(answer)]
                case "accounts.list": [ScriptedEngine.result(.object(["accounts": .array([])]))]
                default: [ScriptedEngine.result(.object([:]))]
                }
            }
        }
        let refreshed = retrying()
        let outcome = await BackgroundWork.refresh(
            open: { OneShotRecord().opening(refreshed) }, until: start.addingTimeInterval(25), focusedOnly: true,
            renewPush: true, now: { start })
        #expect(outcome == .donePushDeferred([]))
        let woken = retrying()
        #expect(await BackgroundWork.renewPush { OneShotRecord().opening(woken) } == .deferred)
    }

    /// The relay's wake hands this launch's token before it renews push.
    @Test func aWakeHandsTheTokenBeforeRenewing() async {
        let scripted = engine([])
        let token = Data([0x01])
        _ = await BackgroundWork.renewPush(open: { OneShotRecord().opening(scripted) }, token: token)
        let commands = await scripted.commands.map(\.command)
        #expect(commands.firstIndex(of: "push.token").map { $0 < (commands.firstIndex(of: "push.renew") ?? 0) } == true)
    }

    /// The relay's wake renews push on the one-shot engine, then closes it.
    @Test func aWakeRenewsPush() async {
        let scripted = engine([])
        let record = OneShotRecord()
        let outcome = await BackgroundWork.renewPush { record.opening(scripted) }
        #expect(outcome == .renewed)
        #expect(await scripted.commands.contains { $0.command == "push.renew" })
        #expect(record.closed.withLock { $0 } == 1)
    }

    /// A wake whose renewal the engine could not finish (no token yet) is not a renewal: the app asks again.
    @Test func aDeferredWakeIsNotARenewal() async {
        let scripted = ScriptedEngine { request, _ in
            request.command == "push.renew"
                ? [ScriptedEngine.result(.object(["deferred": .bool(true)]))] : [ScriptedEngine.result()]
        }
        let outcome = await BackgroundWork.renewPush { OneShotRecord().opening(scripted) }
        #expect(outcome == .deferred)
    }

    /// While the home is held the wake's renewal is skipped: the engine holding it is the app's in
    /// front, which renews push itself, or the extension's, gone within seconds.
    @Test func aWakesRenewalIsSkippedWhileTheHomeIsHeld() async {
        let outcome = await BackgroundWork.renewPush { .held }
        #expect(outcome == .held)
    }

    /// A renewal the engine refused is said so, and the engine still closes.
    @Test func aRefusedRenewalStillCloses() async {
        let scripted = ScriptedEngine { request, _ in
            request.command == "push.renew" ? [ScriptedEngine.error("push_not_offered")] : [ScriptedEngine.result()]
        }
        let record = OneShotRecord()
        let outcome = await BackgroundWork.renewPush { record.opening(scripted) }
        #expect(outcome == .failed)
        #expect(record.closed.withLock { $0 } == 1)
    }
}
