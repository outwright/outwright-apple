// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// The build's providers: whose an address is is the engine's (`accounts.provider`), and every
/// sign-in in the browser too (`accounts.signin`).
@MainActor @Suite struct ProvidersTests {
    private func world(_ providers: [any AccountProvider], _ build: @escaping (FakeMailEngine) async -> Void = { _ in })
        async throws -> MailWorld {
        try await MailWorld.make(prepare: { $0.modules.providers = providers }) { mail in
            await mail.changeAccounts { $0.providers = ["stub.example": "stub"] }
            await build(mail)
        }
    }

    /// An address the engine says is a provider's of the build goes to that provider's sign-in;
    /// any other, or one of a provider the build lacks, to the owner's own server.
    @Test func addressGoesToTheProviderClaimingIt() async throws {
        let stub = FakeProvider("stub")
        let world = try await world([stub])
        #expect(await world.app.setup.provider(claiming: "anna@stub.example")?.id == stub.id)
        #expect(await world.app.setup.provider(claiming: "anna@example.org") == nil)
        let without = try await self.world([])
        #expect(await without.app.setup.provider(claiming: "anna@stub.example") == nil)
    }

    /// A sign-in in the browser adds the account with its provider.
    @Test func aProvidersSignInAddsTheAccount() async throws {
        let world = try await world([FakeProvider("stub")])
        let account = try await world.app.setup.signIn(email: "anna@stub.example", provider: "stub")
        #expect(account.provider == "stub")
        #expect(await world.commands("accounts.signin").first?.params == ["email": "anna@stub.example", "provider": "stub"])
    }

    /// The owner's no on the provider's page is said (as before the switch: "You declined…"); any
    /// other failure says something too.
    @Test func aRefusedSignInSaysWhy() async throws {
        let world = try await world([FakeProvider("stub")]) { mail in await mail.fail("accounts.signin", code: "declined") }
        do throws(ProviderSignInError) {
            _ = try await world.app.setup.signIn(email: "anna@stub.example", provider: "stub")
            Issue.record("signed in")
        } catch {
            guard case .failed(let text) = error else {
                Issue.record("the owner's no said nothing")
                return
            }
            #expect(!text.isEmpty)
        }
        let failing = try await self.world([FakeProvider("stub")]) { mail in await mail.fail("accounts.signin", code: "timed_out") }
        do throws(ProviderSignInError) {
            _ = try await failing.app.setup.signIn(email: "anna@stub.example", provider: "stub")
            Issue.record("signed in")
        } catch {
            guard case .failed(let text) = error else {
                Issue.record("said nothing")
                return
            }
            #expect(!text.isEmpty)
        }
    }

    @Test func accountOfMissingProviderIsUnavailable() async throws {
        let world = try await world([FakeProvider("stub")])
        var account = EngineAccount(
            id: "a", name: "Anna", address: "anna@example.org", provider: AppModel.standard,
            sync: AccountSync(state: nil, pending: 0))
        #expect(!world.app.setup.isUnavailable(account))
        account.provider = "own-server"
        #expect(!world.app.setup.isUnavailable(account), "the id 0.2.3 kept is standard")
        account.provider = ""
        #expect(!world.app.setup.isUnavailable(account), "no provider is standard")
        account.provider = "stub"
        #expect(!world.app.setup.isUnavailable(account))
        account.provider = "gone"
        #expect(world.app.setup.isUnavailable(account))
    }

    @Test func signInAgainOnlyForItsProvider() async throws {
        let world = try await world([FakeProvider("stub")]) { mail in
            let anna = await mail.addAccount("anna@example.org")
            let bo = await mail.addAccount("bo@stub.example")
            await mail.changeAccounts { accounts in
                accounts.change(anna) { $0.state = "sign_in_needed" }
                accounts.change(bo) {
                    $0.provider = "stub"
                    $0.state = "sign_in_needed"
                }
            }
        }
        let ids = world.app.engineAccounts.map(\.id)
        #expect(!world.app.setup.needsSignInAgain(ids[0]))
        #expect(world.app.setup.needsSignInAgain(ids[1]))
    }

    /// Mail is never written from an account this build cannot sync.
    @Test func unavailableAccountIsNotOfferedForWriting() async throws {
        let world = try await world([FakeProvider("stub")]) { mail in
            await mail.addAccount("kept@example.org")
            let gone = await mail.addAccount("gone@example.org")
            await mail.changeAccounts { $0.change(gone) { $0.provider = "gone" } }
        }
        #expect(world.app.engineAccounts.count == 2)
        #expect(world.app.composeAccounts.map(\.email) == ["kept@example.org"])
    }
}
