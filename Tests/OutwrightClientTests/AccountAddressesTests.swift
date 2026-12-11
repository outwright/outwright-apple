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

private let addressesJSON = JSONValue.object(["addresses": .array([.object([
    "address": .string("info@example.org"), "name": .string("Info"), "signature": .string("-- Info"),
    "ownSignature": .bool(true)
])])])

@Suite struct AccountAddressesTests {
    @Test func theAddressesCommandsSayWhatTheyChange() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "accounts.addresses", "accounts.addresses.add", "accounts.addresses.update", "accounts.addresses.remove":
                return [ScriptedEngine.result(addressesJSON)]
            case "accounts.addresses.suggest":
                return [ScriptedEngine.result(.object(["addresses": .array([.object([
                    "address": .string("sales@example.org"), "name": .string("Sales")])]), "fromServer": .bool(true)]))]
            default: return [ScriptedEngine.error("unknown_command")]
            }
        }
        let client = try await started(engine)
        let info = EngineSenderAddress(address: "info@example.org", name: "Info", signature: "-- Info", ownSignature: true)
        #expect(try await client.senderAddresses(accountID) == [info])
        let suggested = try await client.suggestedAddresses(accountID)
        #expect(suggested.fromServer && suggested.addresses == [EngineSenderAddress(address: "sales@example.org", name: "Sales")])
        _ = try await client.addSenderAddress(accountID, address: "sales@example.org", name: "Sales", fromServer: true)
        _ = try await client.updateSenderAddress(accountID, info)
        _ = try await client.removeSenderAddress(accountID, address: "info@example.org")
        #expect(await engine.commands == [
            CommandRequest(command: "accounts.addresses", params: ["id": accountID]),
            CommandRequest(command: "accounts.addresses.suggest", params: ["id": accountID]),
            CommandRequest(command: "accounts.addresses.add", params: [
                "id": accountID, "address": "sales@example.org", "name": "Sales", "from_server": "yes"]),
            CommandRequest(command: "accounts.addresses.update", params: [
                "id": accountID, "address": "info@example.org", "name": "Info", "signature": "-- Info", "own_signature": "yes"]),
            CommandRequest(command: "accounts.addresses.remove", params: ["id": accountID, "address": "info@example.org"])
        ])
    }

    @Test func theListAndComposeNameTheSender() async throws {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "accounts.list":
                return [ScriptedEngine.result(.object(["accounts": .array([.object([
                    "id": .string(accountID), "name": .string("Jo"), "address": .string("jo@example.org"),
                    "provider": .string("standard"), "sync": .object(["pending": .number(0)]),
                    "senders": .array([.object(["address": .string("info@example.org"), "name": .string("Info")])])
                ])])]))]
            case "mail.compose":
                return [ScriptedEngine.result(.object(["account": .string(accountID),
                    "from": .object(["name": .string("Info"), "email": .string("info@example.org")])]))]
            case "mail.write":
                return [ScriptedEngine.result(.object(["draft": .string("m1"), "sent": .bool(false)]))]
            default: return [ScriptedEngine.error("unknown_command")]
            }
        }
        let client = try await started(engine)
        #expect(try await client.accounts().first?.senders == [EngineSender(address: "info@example.org", name: "Info")])
        let start = try await client.compose(.new, account: accountID, from: "info@example.org")
        #expect(start.from == MailAddress(name: "Info", email: "info@example.org"))
        _ = try await client.write(WriteRequest(kind: .new, account: accountID, from: "info@example.org"))
        let commands = await engine.commands
        #expect(commands.dropFirst().first?.params["from"] == "info@example.org")
        #expect(commands.last?.params["from"] == "info@example.org")
    }

    @Test func aDraftFromAnAddressNoLongerTheAccountsIsNamed() {
        #expect(NotSentReason(rawValue: "sender_unknown") == .senderUnknown)
    }
}
