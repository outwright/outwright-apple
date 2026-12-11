// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing
@testable import OutwrightUI

/// The account's addresses as the engine keeps them, for the Addresses screen's tests.
private actor FakeAddresses {
    var list: [JSONValue] = []
    var refuse: [String: (code: Double, text: String)] = [:]

    func setRefused(_ address: String, code: Double, text: String) { refuse[address] = (code, text) }

    func script(_ request: CommandRequest) -> [JSONValue] {
        let p = request.params
        switch request.command {
        case "accounts.addresses":
            return [ScriptedEngine.result(.object(["addresses": .array(list)]))]
        case "accounts.addresses.suggest":
            return [ScriptedEngine.result(.object(["addresses": .array([.object([
                "address": .string("sales@example.org"), "name": .string("Sales")])]), "fromServer": .bool(true)]))]
        case "accounts.addresses.add":
            let address = p["address"] ?? ""
            if let refused = refuse[address] {
                return [ScriptedEngine.error("refused", "refused",
                    payload: .object(["code": .number(refused.code), "text": .string(refused.text)]))]
            }
            list.append(.object(["address": .string(address), "name": .string(p["name"] ?? "")]))
            return [ScriptedEngine.result(.object(["addresses": .array(list)]))]
        case "accounts.addresses.update":
            list = [.object(["address": .string(p["address"] ?? ""), "name": .string(p["name"] ?? ""),
                             "signature": .string(p["signature"] ?? ""), "ownSignature": .bool(p["own_signature"] == "yes")])]
            return [ScriptedEngine.result(.object(["addresses": .array(list)]))]
        case "accounts.addresses.remove":
            list = []
            return [ScriptedEngine.result(.object(["addresses": .array([])]))]
        default:
            return [ScriptedEngine.error("unknown_command")]
        }
    }
}

@MainActor
@Suite struct SenderAddressesTests {
    private func model(changed: @escaping @MainActor () async -> Void = {}) async throws
        -> (SenderAddressesModel, FakeAddresses, ScriptedEngine) {
        let fake = FakeAddresses()
        let engine = ScriptedEngine { request, _ in await fake.script(request) }
        let client = EngineClient(connection: engine, name: "test", version: "1")
        _ = try await client.start()
        let model = SenderAddressesModel(account: "a1", client: client, changed: changed)
        await model.load()
        return (model, fake, engine)
    }

    @Test func addFromServerList() async throws {
        let (model, _, engine) = try await model()
        #expect(model.suggested.map(\.address) == ["sales@example.org"])
        #expect(await model.add(address: "sales@example.org", name: "Sales", fromServer: true))
        #expect(model.addresses.map(\.address) == ["sales@example.org"])
        #expect(model.suggested.isEmpty)
        let add = await engine.commands.first { $0.command == "accounts.addresses.add" }
        #expect(add?.params["from_server"] == "yes")
    }

    @Test func addTypedRefused() async throws {
        let (model, fake, _) = try await model()
        await fake.setRefused("info@example.org", code: 553, text: "5.7.1 Sender not allowed")
        #expect(!(await model.add(address: "info@example.org", name: "", fromServer: false)))
        #expect(model.failure == .refused("553 5.7.1 Sender not allowed"))
        #expect(model.addresses.isEmpty)
    }

    @Test func changeAndRemove() async throws {
        let (model, _, _) = try await model()
        #expect(await model.add(address: "info@example.org", name: "", fromServer: false))
        #expect(await model.update(EngineSenderAddress(address: "info@example.org", name: "Info", signature: "-- I", ownSignature: true)))
        #expect(model.addresses.first?.ownSignature == true && model.addresses.first?.name == "Info")
        await model.remove("info@example.org")
        #expect(model.addresses.isEmpty)
    }

    /// Every change the engine kept is told on, so the app's accounts (compose's From menu) are read
    /// again; a refusal changes nothing and tells nothing.
    @Test func aChangeIsToldOn() async throws {
        var told = 0
        let (model, fake, _) = try await model { told += 1 }
        #expect(await model.add(address: "info@example.org", name: "", fromServer: false))
        #expect(told == 1)
        await fake.setRefused("no@example.org", code: 550, text: "no")
        #expect(!(await model.add(address: "no@example.org", name: "", fromServer: false)))
        #expect(told == 1)
        #expect(await model.update(EngineSenderAddress(address: "info@example.org", name: "Info")))
        #expect(told == 2)
        await model.remove("info@example.org")
        #expect(told == 3)
    }

    /// A refusal shown once is not shown again when adding starts over.
    @Test func addingAgainStartsWithoutTheLastRefusal() async throws {
        let (model, fake, _) = try await model()
        await fake.setRefused("no@example.org", code: 550, text: "no")
        #expect(!(await model.add(address: "no@example.org", name: "", fromServer: false)))
        #expect(model.failure != nil)
        model.startAdding()
        #expect(model.failure == nil)
    }
}
