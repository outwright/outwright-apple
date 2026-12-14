// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

private func started(_ engine: ScriptedEngine) async throws -> EngineClient {
    let client = EngineClient(connection: engine, name: "test", version: "1")
    _ = try await client.start()
    return client
}

private let accountID = "6f1c2e4a-8b3d-4c5e-9f20-1a2b3c4d5e6f"

private func accountJSON(_ id: String, name: String, state: String?, pending: Double = 0) -> JSONValue {
    var sync: [String: JSONValue] = ["pending": .number(pending)]
    if let state { sync["state"] = .string(state) }
    return .object([
        "id": .string(id), "name": .string(name), "address": .string("\(name.lowercased())@example.org"),
        "provider": .string("standard"), "sync": .object(sync)
    ])
}

@Suite struct AccountsTests {
    @Test func accountsReadTheList() async throws {
        let engine = ScriptedEngine { request, _ in
            guard request.command == "accounts.list" else { return [ScriptedEngine.error("unknown_command")] }
            return [ScriptedEngine.result(.object(["accounts": .array([
                accountJSON(accountID, name: "Work", state: "synced", pending: 2),
                accountJSON("b", name: "Home", state: nil),
                accountJSON("c", name: "Later", state: "a_state_from_a_newer_engine")
            ])]))]
        }
        let accounts = try await started(engine).accounts()
        #expect(accounts.map(\.id) == [accountID, "b", "c"])
        #expect(accounts.first?.address == "work@example.org")
        #expect(accounts.first?.sync == AccountSync(state: .synced, pending: 2))
        #expect(accounts[1].sync.state == nil)
        #expect(accounts[2].sync.state == nil)
    }

    /// The accounts being removed come apart from the accounts, their counts kept within reason
    /// whatever the engine says; an engine that sends none has none.
    @Test func accountsBeingRemovedComeApart() async throws {
        let engine = ScriptedEngine { _, _ in
            [ScriptedEngine.result(.object([
                "accounts": .array([accountJSON(accountID, name: "Work", state: "synced")]),
                "leaving": .array([
                    .object(["id": .string("b"), "address": .string("b@example.org"), "deleted": .number(5), "total": .number(9)]),
                    .object(["id": .string("c"), "deleted": .number(-3), "total": .number(-1)]),
                    .object(["id": .string("d"), "deleted": .number(12), "total": .number(4)])
                ])
            ]))]
        }
        let list = try await started(engine).accountList()
        #expect(list.accounts.map(\.id) == [accountID])
        #expect(list.leaving.map(\.id) == ["b", "c", "d"])
        #expect(list.leaving.map(\.progress) == [
            RemoveProgress(deleted: 5, total: 9), RemoveProgress(deleted: 0, total: 0), RemoveProgress(deleted: 4, total: 4)
        ])
        let none = ScriptedEngine { _, _ in
            [ScriptedEngine.result(.object(["accounts": .array([accountJSON(accountID, name: "Work", state: "synced")])]))]
        }
        #expect(try await started(none).accountList().leaving.isEmpty)
    }

    /// Each account carries what needs the owner's attention, as the engine holds it; none is none.
    @Test func accountsCarryTheirAttention() async throws {
        let engine = ScriptedEngine { _, _ in
            var work = accountJSON(accountID, name: "Work", state: "error").objectMembers
            work["attention"] = .array([
                .object(["id": .string("send.failed"), "code": .string("smtp.rejected.554")]),
                .object(["id": .string("mail.failed"), "code": .string("imap.net"), "retryable": .bool(true)]),
                .object(["id": .string("smime.expiring"), "at": .string("2027-01-02T03:04:05Z")])
            ])
            var home = accountJSON("b", name: "Home", state: "synced").objectMembers
            home["attention"] = .array([])
            return [ScriptedEngine.result(.object(["accounts": .array([.object(work), .object(home)])]))]
        }
        let accounts = try await started(engine).accounts()
        #expect(accounts.first?.attention == [
            EngineAttention(id: "send.failed", code: "smtp.rejected.554"),
            EngineAttention(id: "mail.failed", code: "imap.net", retryable: true),
            EngineAttention(id: "smime.expiring", moment: Date(timeIntervalSince1970: 1_798_859_045))
        ])
        #expect(accounts.last?.attention == [])
    }

    /// A daemon from before `attention` lists none: that is "not said", never "nothing".
    @Test func accountsFromAnOlderDaemonSayNoAttention() async throws {
        let engine = ScriptedEngine { _, _ in
            [ScriptedEngine.result(.object(["accounts": .array([accountJSON(accountID, name: "Work", state: "synced")])]))]
        }
        let accounts = try await started(engine).accounts()
        #expect(accounts.first?.attention == nil)
    }

    @Test func removeNamesTheAccount() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "accounts.remove": return [ScriptedEngine.result(.object(["id": .string(request.params["id"] ?? "")]))]
            default: return [ScriptedEngine.error("unknown_command")]
            }
        }
        let client = try await started(engine)
        try await client.removeAccount(accountID)
        #expect(await engine.commands == [CommandRequest(command: "accounts.remove", params: ["id": accountID])])
    }

    @Test func removingAnAccountTellsHowFarItHasGot() async throws {
        let engine = ScriptedEngine()
        await engine.setSessionScript { request, _, session in
            for deleted in [0, 400, 1000] {
                let step: JSONValue = .object(["deleted": .number(Double(deleted)), "total": .number(1000)])
                await engine.emit(ScriptedEngine.progress("Deleted", payload: step), session: session)
            }
            return [ScriptedEngine.result(.object(["id": .string(request.params["id"] ?? "")]))]
        }
        let client = try await started(engine)
        let seen = Seen()
        try await client.removeAccount(accountID) { seen.add($0) }
        #expect(seen.all == [
            RemoveProgress(deleted: 0, total: 1000), RemoveProgress(deleted: 400, total: 1000),
            RemoveProgress(deleted: 1000, total: 1000)
        ])
    }

    @Test func anAccountGoneIsTheEnginesError() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.error("not_found", "no account")] }
        let client = try await started(engine)
        await #expect(throws: ClientError.engine(code: "not_found", message: "no account", payload: nil)) {
            try await client.removeAccount(accountID)
        }
    }
}

@Suite struct SyncCommandsTests {
    @Test func refreshSendsTheAreaAndWhatItNames() async throws {
        let engine = ScriptedEngine { request, _ in
            if request.command == "sync.zone_changed" {
                return [ScriptedEngine.result(.object(["zone": .string(request.params["zone"] ?? "")]))]
            }
            guard request.command == "sync.refresh" else { return [ScriptedEngine.result(.object([:]))] }
            let account = JSONValue.object([
                "id": .string(accountID), "state": .string("offline"), "pending": .number(1)
            ])
            return [ScriptedEngine.result(.object(["accounts": .array([account])]))]
        }
        let client = try await started(engine)
        let standing = try await client.refresh(area: .shown, account: accountID, folder: "f7")
        #expect(standing == [AccountStanding(id: accountID, sync: AccountSync(state: .offline, pending: 1))])
        _ = try await client.refresh()
        try await client.networkChanged()
        try await client.dayChanged()
        #expect(try await client.zoneChanged("Europe/Stockholm") == "Europe/Stockholm")
        #expect(await engine.commands == [
            CommandRequest(command: "sync.refresh", params: ["area": "shown", "account": accountID, "folder": "f7"]),
            CommandRequest(command: "sync.refresh", params: ["area": "all"]),
            CommandRequest(command: "sync.network_changed"),
            CommandRequest(command: "sync.day_changed"),
            CommandRequest(command: "sync.zone_changed", params: ["zone": "Europe/Stockholm"])
        ])
    }

    /// The Mac's Sync button doesn't wait for the refresh: `wait` no; a pull waits, as by default.
    @Test func aRefreshThatDoesNotWaitSaysSo() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["accounts": .array([])]))] }
        let client = try await started(engine)
        _ = try await client.refresh(wait: false)
        _ = try await client.refresh(area: .shown)
        let refreshes = await engine.commands.filter { $0.command == "sync.refresh" }
        #expect(refreshes.map(\.params) == [["area": "all", "wait": "no"], ["area": "shown"]])
    }

    /// A daemon from before `wait` (its catalog lists no such param of `sync.refresh`) refuses it:
    /// the refresh is asked for as before, waiting; the catalog is read once per connection.
    @Test func anOlderDaemonIsAskedToRefreshWithoutWait() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "commands":
                let refresh = JSONValue.object([
                    "name": .string("sync.refresh"),
                    "params": .array([.object(["name": .string("area"), "kind": .string("string")])])
                ])
                return [ScriptedEngine.result(.object(["commands": .array([refresh])]))]
            case "sync.refresh" where request.params["wait"] != nil:
                return [ScriptedEngine.error("resolve_failed", "sync.refresh takes no wait")]
            default:
                return [ScriptedEngine.result(.object(["accounts": .array([])]))]
            }
        }
        await engine.holdToNoContract()
        let client = try await started(engine)
        _ = try await client.refresh(wait: false)
        _ = try await client.refresh(wait: false)
        let refreshes = await engine.commands.filter { $0.command == "sync.refresh" }
        #expect(refreshes.map(\.params) == [["area": "all"], ["area": "all"]])
        #expect(await engine.commands.filter { $0.command == "commands" }.count == 1)
    }

    /// Whether the connection is metered goes to the engine as `sync.metered`, yes or no.
    @Test func aMeteredConnectionIsToldAsYesOrNo() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["metered": .bool(true)]))] }
        let client = try await started(engine)
        try await client.connectionMetered(true)
        try await client.connectionMetered(false)
        #expect(await engine.commands == [
            CommandRequest(command: "sync.metered", params: ["metered": "yes"]),
            CommandRequest(command: "sync.metered", params: ["metered": "no"])
        ])
    }

    @Test func aRefreshThatDoesNotReadIsMalformed() async throws {
        let engine = ScriptedEngine { _, _ in [ScriptedEngine.result(.object(["accounts": .string("many")]))] }
        let client = try await started(engine)
        await #expect(throws: ClientError.malformed) { _ = try await client.refresh() }
    }
}

@Suite struct EngineBuildTests {
    @Test func theBuildsValuesGoUnderTheEnginesKeys() throws {
        let info = [
            "OutwrightMicrosoft": "YES", "OutwrightMicrosoftClientID": "client",
            "OutwrightMicrosoftRedirect": "msauth://x",
            "OutwrightOpenPGP": "YES", "OutwrightSMIME": "NO", "OutwrightPlus": "YES",
            "OutwrightRelay": "https://relay.example.org/v1", "OutwrightAPNsEnvironment": "development",
            "OutwrightAppGroup": "group.org.example", "OutwrightPlan": "full", "OutwrightUsageSite": "not the engine's"
        ]
        let data = EngineBuild.values { info[$0] }
        let read = try JSONDecoder().decode([String: String].self, from: data)
        #expect(read == [
            "microsoft": "YES", "microsoft_client_id": "client", "microsoft_redirect": "msauth://x", "openpgp": "YES",
            "smime": "NO", "plus": "YES", "relay": "https://relay.example.org/v1", "apns_environment": "development",
            "app_group": "group.org.example", "plan": "full"
        ])
    }

    /// Read straight from an Info.plist (the notification extension's): a value left unset, which
    /// reaches it as nothing or as its own `$(NAME)`, is no value.
    @Test func anInfoPlistsUnsetValuesAreNone() throws {
        let info: [String: Any] = [
            "OutwrightRelay": " https://relay.example.org/v1 ", "OutwrightAppGroup": "$(OUTWRIGHT_APP_GROUP)",
            "OutwrightPlus": "", "OutwrightOpenPGP": 1
        ]
        let read = try JSONDecoder().decode([String: String].self, from: EngineBuild.values(info: info))
        #expect(read == ["relay": "https://relay.example.org/v1"])
        #expect(EngineBuild.value("OutwrightAppGroup", info: info) == nil)
        #expect(EngineBuild.value("OutwrightAppGroup", info: ["OutwrightAppGroup": "group.org.example"]) == "group.org.example")
    }

    /// The build's one version (OutwrightVersion, the commit's on a local build) is what the app
    /// shows and what the engine answers with; a build without it falls back to the bundle's.
    @Test func theAppAndTheEngineShowOneVersion() throws {
        let info: [String: Any] = ["OutwrightVersion": "0.2.3-abc1234", "CFBundleShortVersionString": "0.2"]
        #expect(EngineBuild.version(info: info) == "0.2.3-abc1234")
        let read = try JSONDecoder().decode([String: String].self, from: EngineBuild.values(info: info))
        #expect(read["version"] == "0.2.3-abc1234")

        let bare: [String: Any] = ["OutwrightVersion": "$(OUTWRIGHT_VERSION)", "CFBundleShortVersionString": "0.2"]
        #expect(EngineBuild.version(info: bare) == "0.2")
        let readBare = try JSONDecoder().decode([String: String].self, from: EngineBuild.values(info: bare))
        #expect(readBare["version"] == "0.2")
    }

    @Test func anOpenBuildGivesNone() throws {
        let read = try JSONDecoder().decode([String: String].self, from: EngineBuild.values { _ in nil })
        #expect(read.isEmpty)
    }
}

private extension JSONValue {
    var objectMembers: [String: JSONValue] {
        if case .object(let members) = self { return members }
        return [:]
    }
}

/// What a removal told, kept from any thread.
private final class Seen: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var steps: [RemoveProgress] = []

    func add(_ step: RemoveProgress) { lock.withLock { steps.append(step) } }
    var all: [RemoveProgress] { lock.withLock { steps } }
}
