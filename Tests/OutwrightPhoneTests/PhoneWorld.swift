// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization

@testable import OutwrightPhone
@testable import OutwrightUI

/// What happened, in order, across the app's engine and the one-shot engine.
final class Steps: Sendable {
    let taken = Mutex<[String]>([])
    let suspensions = Mutex<[Duration]>([])
    let deadlines = Mutex<[Date]>([])
    let posted = Mutex<[PlannedNotice]>([])

    func note(_ step: String) { taken.withLock { $0.append(step) } }
    var all: [String] { taken.withLock { $0 } }
}

/// The app's own engine host, recording its suspensions.
actor StepHost: EngineHosting {
    let steps: Steps

    init(steps: Steps) {
        self.steps = steps
    }

    func connection() throws(EngineHostFailure) -> any EngineConnection {
        throw EngineHostFailure(reason: "not started in these tests")
    }

    func suspend(grace: Duration) async throws(EngineHostFailure) {
        steps.note("suspend")
        steps.suspensions.withLock { $0.append(grace) }
    }

    func resume() async throws(EngineHostFailure) {
        steps.note("resume")
    }
}

/// A one-shot engine with one account, `a1`, and `notices` of new mail for it.
func oneShotEngine(notices: Int) -> ScriptedEngine {
    ScriptedEngine { request, _ in
        switch request.command {
        case "accounts.list":
            let account: JSONValue = .object([
                "id": .string("a1"), "name": .string("Work"), "address": .string("a1@example.org"),
                "provider": .string("imap"), "sync": .object(["pending": .number(0), "state": .string("synced")])
            ])
            return [ScriptedEngine.result(.object(["accounts": .array([account])]))]
        case "push.status":
            let row: JSONValue = .object(["account": .string("a1"), "enabled": .bool(false)])
            return [ScriptedEngine.result(.object(["offered": .bool(true), "accounts": .array([row])]))]
        case "mail.new_notices":
            let waiting = (0 ..< notices).map { number in
                JSONValue.object([
                    "account": .string("a1"), "message": .string("m\(number + 1)"),
                    "from": .object(["name": .string("Bo"), "email": .string("bo@example.org")]),
                    "subject": .string("Subject \(number)"), "protected": .bool(false), "focused": .bool(true)
                ])
            }
            return [ScriptedEngine.result(.object(["notices": .array(waiting)]))]
        default:
            return [ScriptedEngine.result(.object([:]))]
        }
    }
}

/// UIKit's background task as a test sees it: its begin and end noted, and its expiry fired by hand.
@MainActor
final class StepTasks: GraceTasks {
    let steps: Steps?
    private(set) var expired: (@MainActor () -> Void)?

    init(steps: Steps?) {
        self.steps = steps
    }

    var remaining: TimeInterval { 30 }

    func begin(expired: @escaping @MainActor () -> Void) -> Bool {
        steps?.note("begin")
        self.expired = expired
        return true
    }

    func end() {
        steps?.note("end")
    }
}

/// iOS's refresh scheduler, recording what it was asked.
final class FakeScheduler: RefreshScheduling, @unchecked Sendable {
    var cancelled: [String] = []
    var submitted: [(identifier: String, earliest: Date)] = []
    /// What every submit is refused with, when it is.
    var refusal: PlatformError?

    func cancel(_ identifier: String) { cancelled.append(identifier) }

    func submit(_ identifier: String, earliest: Date) throws(PlatformError) {
        if let refusal { throw refusal }
        submitted.append((identifier, earliest))
    }
}

/// UIKit's background task as the grace sees it.
@MainActor
final class FakeGraceTasks: GraceTasks {
    var remaining: TimeInterval
    var grants: Bool
    var began = 0
    var ended = 0
    var expiry: (@MainActor () -> Void)?

    init(remaining: TimeInterval, grants: Bool = true) {
        self.remaining = remaining
        self.grants = grants
    }

    func begin(expired: @escaping @MainActor () -> Void) -> Bool {
        began += 1
        expiry = expired
        return grants
    }

    func end() { ended += 1 }
}

/// Defaults of a suite of their own, removed afterwards.
func scratchDefaults() -> UserDefaults {
    let name = "phone-tests-\(UUID().uuidString)"
    return UserDefaults(suiteName: name) ?? .standard
}
