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
@Suite struct BackgroundWorkScenarioTests {
    @Test(.scenario) func theRefreshAndTheWake() async throws {
        try await step("every account but one waiting for sign-in is refreshed, sharing the time") {
            let scripted = engine([account("a1"), account("a2", state: "sign_in_needed"), account("a3", state: nil)])
            let record = OneShotRecord()
            let outcome = await BackgroundWork.refresh(
                open: { record.opening(scripted) }, until: start.addingTimeInterval(25), focusedOnly: true,
                renewPush: false, now: { start })
            #expect(record.accounts == ["a1", "a3"])
            #expect(outcome == .done([]))

            let sharing = engine([account("a1"), account("a2")])
            let shared = OneShotRecord()
            _ = await BackgroundWork.refresh(
                open: { shared.opening(sharing) }, until: start.addingTimeInterval(22), focusedOnly: true,
                renewPush: false, now: { start })
            #expect(shared.refreshed.withLock { $0.map(\.deadline) } == [start.addingTimeInterval(10), start.addingTimeInterval(20)])
        }

        try await step("a cancelled refresh closes the engine at once and leaves push to renew") {
            for renew in [false, true] {
                let scripted = engine([account("a1"), account("a2")])
                let slow = SlowOneShot()
                defer { slow.stop.open() }
                let refresh = Task {
                    await BackgroundWork.refresh(
                        open: { slow.opening(scripted) }, until: Date().addingTimeInterval(3600), focusedOnly: true,
                        renewPush: renew)
                }
                try await waitUntilAsync("the account refreshing") { slow.refreshing.withLock { $0 } }
                refresh.cancel()
                // It ends at once: the account's refresh interrupted, never waited out (#247).
                let outcome = try await finished(refresh, "the cancelled refresh").get()
                #expect(slow.interrupted.withLock { $0 })
                #expect(slow.closed.withLock { $0 } == 1)
                // A refresh iOS ends before push was renewed says the renewal is still to be done.
                if renew { #expect(outcome == .donePushDeferred([])) }
            }
        }

        try await step("the engine closes after the work, notices are claimed for accounts without push, with Focused off every new message") {
            let closing = engine([account("a1")])
            let record = OneShotRecord()
            _ = await BackgroundWork.refresh(
                open: { record.opening(closing) }, until: start.addingTimeInterval(25), focusedOnly: true,
                renewPush: true, now: { start })
            #expect(record.closed.withLock { $0 } == 1)
            #expect(await closing.commands.contains { $0.command == "push.renew" })

            let notDue = engine([account("a1")])
            _ = await BackgroundWork.refresh(
                open: { OneShotRecord().opening(notDue) }, until: start.addingTimeInterval(25), focusedOnly: true,
                renewPush: false, now: { start })
            #expect(await notDue.commands.contains { $0.command == "push.renew" } == false)

            let scripted = engine(
                [account("a1", name: "Anna"), account("a2", name: "Bo")], pushed: ["a1"],
                notices: ["a1": [notice("a1", 1)], "a2": [notice("a2", 2), notice("a2", 3, focused: false)]])
            let outcome = await BackgroundWork.refresh(
                open: { OneShotRecord().opening(scripted) }, until: start.addingTimeInterval(25), focusedOnly: true,
                renewPush: false, now: { start })
            guard case .done(let batches) = outcome else {
                Issue.record("no notices: \(outcome)")
                return
            }
            #expect(batches.map(\.account) == ["a2"] && batches.first?.name == "Bo")
            #expect(batches.first?.notices.map(\.message) == ["m2"])
            #expect(await scripted.commands.filter { $0.command == "mail.new_notices" }.map { $0.params["account"] } == ["a2"])

            let everything = engine([account("a2")], notices: ["a2": [notice("a2", 2), notice("a2", 3, focused: false)]])
            let all = await BackgroundWork.refresh(
                open: { OneShotRecord().opening(everything) }, until: start.addingTimeInterval(25), focusedOnly: false,
                renewPush: false, now: { start })
            guard case .done(let announced) = all else {
                Issue.record("no notices: \(all)")
                return
            }
            #expect(announced.first?.notices.map(\.message) == ["m2", "m3"])
        }

        try await step("no push status claims nothing, a held home refreshes nothing") {
            let unknown = engine([account("a2")], notices: ["a2": [notice("a2", 2)]], pushStatusFails: true)
            let outcome = await BackgroundWork.refresh(
                open: { OneShotRecord().opening(unknown) }, until: start.addingTimeInterval(25), focusedOnly: true,
                renewPush: false, now: { start })
            #expect(outcome == .done([]))
            #expect(await unknown.commands.contains { $0.command == "mail.new_notices" } == false)

            let held = await BackgroundWork.refresh(
                open: { .held }, until: start.addingTimeInterval(25), focusedOnly: true, renewPush: true, now: { start })
            #expect(held == .held)
        }

        try await step("the token is handed before anything else, in a refresh and in a wake, which renews push and closes") {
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

            let waking = engine([])
            let record = OneShotRecord()
            #expect(await BackgroundWork.renewPush(open: { record.opening(waking) }, token: Data([0x01])) == .renewed)
            let order = await waking.commands.map(\.command)
            #expect(order.firstIndex(of: "push.token").map { $0 < (order.firstIndex(of: "push.renew") ?? 0) } == true)
            #expect(record.closed.withLock { $0 } == 1)
        }

        try await step("a deferred wake or a renewal naming a retry is not a renewal, a wake's renewal is skipped while the home is held, a refused renewal still closes") {
            let deferred = ScriptedEngine { request, _ in
                request.command == "push.renew"
                    ? [ScriptedEngine.result(.object(["deferred": .bool(true)]))] : [ScriptedEngine.result()]
            }
            #expect(await BackgroundWork.renewPush { OneShotRecord().opening(deferred) } == .deferred)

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

            #expect(await BackgroundWork.renewPush { .held } == .held)

            let refusing = ScriptedEngine { request, _ in
                request.command == "push.renew" ? [ScriptedEngine.error("push_not_offered")] : [ScriptedEngine.result()]
            }
            let record = OneShotRecord()
            #expect(await BackgroundWork.renewPush { record.opening(refusing) } == .failed)
            #expect(record.closed.withLock { $0 } == 1)
        }

        try await step("failures are noted: engine does not open or start, refused renewal, failed account refresh, refused token; a good refresh notes nothing") {
            let folder = PhoneLogFolder()
            defer { folder.remove() }
            let opening = await BackgroundWork.refresh(
                open: { .failed(cause: "noHome") }, until: start.addingTimeInterval(25), focusedOnly: true,
                renewPush: false, log: folder.log, now: { start })
            #expect(opening == .failed)

            let dead = engine([account("a1")])
            await dead.close()
            let starting = await BackgroundWork.refresh(
                open: { OneShotRecord().opening(dead) }, until: start.addingTimeInterval(25), focusedOnly: true,
                renewPush: false, log: folder.log, now: { start })
            #expect(starting == .failed)

            let refusing = ScriptedEngine { request, _ in
                request.command == "push.renew" ? [ScriptedEngine.error("push_not_offered")] : [ScriptedEngine.result()]
            }
            let refusingWake = ScriptedEngine { request, _ in
                request.command == "push.renew" ? [ScriptedEngine.error("push_not_offered")] : [ScriptedEngine.result()]
            }
            _ = await BackgroundWork.refresh(
                open: { OneShotRecord().opening(refusing) }, until: start.addingTimeInterval(25), focusedOnly: true,
                renewPush: true, log: folder.log, now: { start })
            _ = await BackgroundWork.renewPush(open: { OneShotRecord().opening(refusingWake) }, log: folder.log)
            _ = await BackgroundWork.renewPush(open: { .failed(cause: "noHome") }, log: folder.log)
            #expect(folder.entries().map { $0?.cause } == [
                "noHome", "closed", "push_not_offered", "push_not_offered", "noHome"
            ])

            let tokens = PhoneLogFolder()
            defer { tokens.remove() }
            let refusingToken = {
                ScriptedEngine { request, _ in
                    switch request.command {
                    case "push.token": [ScriptedEngine.error("token_refused")]
                    case "accounts.list": [ScriptedEngine.result(.object(["accounts": .array([])]))]
                    default: [ScriptedEngine.result(.object([:]))]
                    }
                }
            }
            let woken = refusingToken()
            let renewed = await BackgroundWork.renewPush(
                open: { OneShotRecord().opening(woken) }, token: Data([0x01]), log: tokens.log)
            #expect(renewed == .renewed)
            let refreshed = refusingToken()
            _ = await BackgroundWork.refresh(
                open: { OneShotRecord().opening(refreshed) }, until: start.addingTimeInterval(25), focusedOnly: true,
                renewPush: false, token: Data([0x01]), log: tokens.log, now: { start })
            #expect(tokens.entries().map { $0?.place } == ["wake.token", "refresh.token"])
            #expect(tokens.entries().map { $0?.cause } == ["token_refused", "token_refused"])

            let failing = PhoneLogFolder()
            defer { failing.remove() }
            let scripted = engine([account("a1"), account("a2")])
            let done = Mutex<[String]>([])
            let flaky = OneShotOpening.opened(OneShotEngine(
                connection: scripted,
                refresh: { account, _ throws(PlatformError) in
                    done.withLock { $0.append(account) }
                    if account == "a1" { throw PlatformError(text: "engine: store_locked") }
                },
                close: {}))
            _ = await BackgroundWork.refresh(
                open: { flaky }, until: start.addingTimeInterval(25), focusedOnly: true, renewPush: false,
                log: failing.log, now: { start })
            #expect(done.withLock { $0 } == ["a1", "a2"])
            #expect(failing.entries().map { $0?.cause } == ["engine: store_locked"])

            let quiet = PhoneLogFolder()
            defer { quiet.remove() }
            let good = engine([account("a1")])
            _ = await BackgroundWork.refresh(
                open: { OneShotRecord().opening(good) }, until: start.addingTimeInterval(25), focusedOnly: true,
                renewPush: true, log: quiet.log, now: { start })
            #expect(quiet.entries().isEmpty)
        }
    }
}
