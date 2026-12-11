// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing
@testable import OutwrightUI

@MainActor
@Suite struct ComposeFromTests {
    static let anna = ComposeAccount(
        id: "a1", name: "Anna", email: "anna@example.org",
        senders: [EngineSender(address: "info@example.org", name: "Info"), EngineSender(address: "sales@example.org")])
    static let bo = ComposeAccount(id: "a2", name: "Bo", email: "bo@other.example")

    @Test func fromMenuListsAddresses() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model(.new, accounts: [Self.anna, Self.bo], accountInView: "a1")
        #expect(model.senders.map(\.address) == ["", "info@example.org", "sales@example.org", ""])
        #expect(model.senders.map(\.account) == ["a1", "a1", "a1", "a2"])
        let alone = try await rig.model(.new, accounts: [ComposeRig.anna], accountInView: "a1")
        #expect(alone.senders.count == 1)
    }

    @Test func aReplyStartsFromTheAddressTheEngineChose() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("reply", ["account": .string("a1"), "from": .object(["email": .string("INFO@example.org")]),
                                          "text": .string("\n\n"), "reply": .bool(true)])
        }
        let model = try await rig.model(.reply("m1"), accounts: [Self.anna])
        #expect(model.sender == ComposeSender(account: "a1", address: "info@example.org"))
    }

    @Test func changingFromSwapsSignature() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("new", ["account": .string("a1"), "text": .string("\n\nAnna A\n"), "signature": .string("Anna A")])
            await writing.setSignature("Info I", for: "a1|info@example.org")
        }
        let model = try await rig.model(.new, accounts: [Self.anna], accountInView: "a1")
        let editor = FakeComposeEditor()
        model.editor = editor
        model.choose(ComposeSender(account: "a1", address: "info@example.org"))
        await model.signatureSwap?.value
        #expect(editor.signatures == ["Info I"])
    }

    @Test func theWriteCarriesTheChosenAddress() async throws {
        let rig = try await ComposeRig.make()
        let model = try await rig.model(.new, accounts: [Self.anna], accountInView: "a1")
        model.choose(ComposeSender(account: "a1", address: "info@example.org"))
        await model.signatureSwap?.value
        model.subject = "Hej"
        try await model.close()
        #expect(await rig.writes().last?["from"] == "info@example.org")
        let own = try await rig.model(.new, accounts: [Self.anna], accountInView: "a1")
        own.subject = "Hej"
        try await own.close()
        #expect(await rig.writes().last?["from"] == "anna@example.org")
    }
}

@MainActor
@Suite struct ComposeFromGoneTests {
    /// A draft kept from an address the account no longer has opens from the account's own, and
    /// compose says which address it was kept from until the owner picks one.
    @Test func aDraftFromAnAddressGoneSaysSo() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", ["account": .string("a1"), "from": .object(["email": .string("anna@example.org")]),
                                          "from_gone": .string("old@example.org"), "text": .string("Hej")])
        }
        let model = try await rig.model(.draft("d1"), accounts: [ComposeFromTests.anna])
        #expect(model.fromGone == "old@example.org")
        #expect(model.sender == ComposeSender(account: "a1"))
        model.choose(ComposeSender(account: "a1", address: "info@example.org"))
        await model.signatureSwap?.value
        #expect(model.fromGone == nil)
    }

    @Test func aDraftFromOneOfTheAddressesSaysNothing() async throws {
        let rig = try await ComposeRig.make { writing in
            await writing.start("draft", ["account": .string("a1"), "from": .object(["email": .string("info@example.org")]),
                                          "text": .string("Hej")])
        }
        let model = try await rig.model(.draft("d1"), accounts: [ComposeFromTests.anna])
        #expect(model.fromGone == nil)
    }
}
