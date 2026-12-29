// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Synchronization

@testable import OutwrightHandover
@testable import OutwrightUI

/// An engine host in memory for the app's model.
actor Host: EngineHosting {
    func connection() throws(EngineHostFailure) -> any EngineConnection { throw EngineHostFailure(reason: "none") }
    func suspend(grace: Duration) throws(EngineHostFailure) {}
    func resume() throws(EngineHostFailure) {}
}

/// A command held until the test lets it go: `reached` waits for it to come, `release` lets it
/// answer. Both waits end at the hang guard, so a held command nobody releases fails the test.
final class HeldCommand: Sendable {
    private let came = TestGate()
    private let released = TestGate()

    /// The command came; waits for its release.
    func hold() async {
        came.open()
        await released.wait()
    }

    /// Waits until the command has come.
    func reached(fileID: String = #fileID, line: Int = #line) async throws {
        try await waitUntilAsync("the held command came", fileID: fileID, line: line) { came.isOpen }
    }

    /// Lets the command answer.
    func release() { released.open() }
}

/// The engine the handover hands to: it answers every command, keeps what the handover sent, fails
/// the commands named in `failing` while they are there, and answers a command given its own
/// answer (`answer(_:with:)`) with that. Each app made on it (`app(_:parts:)`, a launch) gets a
/// connection of its own, as each launch does; what was sent is read across all of them.
final class HandedEngine: Sendable {
    private let connections = Mutex<[ScriptedEngine]>([])
    private let failing = Mutex<[String: String]>([:])
    private let answers = Mutex<[String: [JSONValue]]>([:])
    private let calendarIDs = Mutex<[String: String]>([:])
    private let held = Mutex<[String: HeldCommand]>([:])

    /// A new connection to the engine, answering as it does.
    private func connect() -> ScriptedEngine {
        let engine = ScriptedEngine { [weak self] request, _ in
            await self?.answer(request) ?? [ScriptedEngine.result()]
        }
        connections.withLock { $0.append(engine) }
        return engine
    }

    /// What the engine answers `request` with.
    private func answer(_ request: CommandRequest) async -> [JSONValue] {
        if let held = held.withLock({ $0[request.command] }) {
            await held.hold()
        }
        if let code = failing.withLock({ $0[request.command] }) {
            return [ScriptedEngine.error(code, "no")]
        }
        if let answer = answers.withLock({ $0[request.command] }) {
            return answer
        }
        switch request.command {
        case "setup.import":
            return [ScriptedEngine.result(.object([
                "added": .array([.object(["kind": .string("account"), "label": .string("pat@example.org")])])
            ]))]
        case "push.import_registry":
            return [ScriptedEngine.result(.object([
                "registrations": .number(1), "issued": .number(0), "skipped": .number(0)
            ]))]
        case "accounts.list":
            return [ScriptedEngine.result(.object(["accounts": .array([])]))]
        case "mail.focus":
            return [ScriptedEngine.result(.object(["moved": .number(0)]))]
        case "mail.favorite":
            return [ScriptedEngine.result(.object([
                "id": .string(request.params["folder"] ?? ""), "favorite": .bool(request.params["on"] == "yes")
            ]))]
        case "calendar.find":
            guard let id = calendarIDs.withLock({ $0[request.params["href"] ?? ""] }) else {
                return [ScriptedEngine.error("not_found")]
            }
            return [ScriptedEngine.result(.object(["calendar": .string(id)]))]
        default:
            return [ScriptedEngine.result()]
        }
    }

    /// The command waits, when it comes, until the returned hold is released.
    func hold(_ command: String) -> HeldCommand {
        let hold = HeldCommand()
        held.withLock { $0[command] = hold }
        return hold
    }

    func fail(_ command: String?, code: String = "server_failed") {
        failing.withLock { $0 = command.map { [$0: code] } ?? [:] }
    }

    /// The calendars the engine has, by the address their server gave them.
    func calendars(_ byHref: [String: String]) {
        calendarIDs.withLock { $0 = byHref }
    }

    /// The command answers with this from now on; nil goes back to the usual answer.
    func answer(_ command: String, with events: [JSONValue]?) {
        answers.withLock { $0[command] = events }
    }

    /// setup.import's report from now on: the account added, and these skipped.
    func report(skipping skipped: [(kind: String, label: String, reason: String)]) {
        answer("setup.import", with: [ScriptedEngine.result(.object([
            "added": .array([.object(["kind": .string("account"), "label": .string("pat@example.org")])]),
            "skipped": .array(skipped.map { skip in
                .object([
                    "item": .object(["kind": .string(skip.kind), "label": .string(skip.label)]),
                    "reason": .string(skip.reason)
                ])
            })
        ]))])
    }

    /// Every command the apps ran, on every connection.
    func sent(_ command: String) async -> [CommandRequest] {
        var sent: [CommandRequest] = []
        for connection in connections.withLock({ $0 }) {
            sent += await connection.commands.filter { $0.command == command }
        }
        return sent
    }

    /// Every settings request the apps sent, on every connection.
    func settingsRequests() async -> [JSONValue] {
        var requests: [JSONValue] = []
        for connection in connections.withLock({ $0 }) {
            requests += await connection.settingsRequests
        }
        return requests
    }

    /// The settings the handover set, by key.
    func settingsSet() async -> [String: JSONValue] {
        var set: [String: JSONValue] = [:]
        for settings in await settingsRequests() {
            guard settings["operation"]?.string == "settings.set", let key = settings["key"]?.string else { continue }
            set[key] = settings["value"] ?? .null
        }
        return set
    }

    @MainActor
    func app(_ phone: OldPhone, parts: [any OldSetupPart] = []) -> AppModel {
        let app = AppModel(client: AppModel.engineClient(connect()), host: Host())
        app.handover.reader = phone.handover(parts: parts)
        app.handover.defaults = phone.defaults
        return app
    }
}

/// A closed part as a build adds one (OpenPGP's keys, S/MIME's certificates).
struct KeysPart: OldSetupPart {
    let name = "openpgp"
    let version = 1
    let title = "OpenPGP keys"
    let keychainPrefix = "openpgp."

    func export(_ context: OldSetupContext) throws(HandoverError) -> Data {
        guard let key = try context.keychain.text(service: OldKeychainServices.engine, account: "openpgp.ABCD") else {
            return Data(#"{"ownKeys":[]}"#.utf8)
        }
        let address = context.accounts.first?.email ?? ""
        return Data(#"{"ownKeys":[{"address":"\#(address)","secretKey":"\#(key)"}]}"#.utf8)
    }

    func files(in applicationSupport: URL) -> [URL] {
        Self.sqliteFiles(applicationSupport.appendingPathComponent("openpgp.sqlite"))
    }
}
