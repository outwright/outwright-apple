// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// A provider whose accounts sign in with an app password (Gmail): Add account asks only for the
/// password, with the provider's help, and the engine's servers are used as found. Its servers and
/// whose an address is are the engine's (Go: TestDiscoverGivesGmailsServers,
/// TestTheProviderOfAGmailAddress, TestAddGmailUsesItsServers).
@MainActor @Suite struct AppPasswordProviderTests {
    private let help = AppPasswordSignIn(
        fieldTitle: "App password", note: "Make one first.", linkTitle: "Open the page",
        page: URL(string: "https://example.org/app-passwords")!, refused: "It didn't take the app password.")

    private func world(_ change: @escaping @Sendable (inout FakeAccounts) -> Void = { _ in }) async throws -> MailWorld {
        let provider = FakeProvider("mailer", signIn: .appPassword(help))
        return try await MailWorld.make(prepare: { $0.modules.providers = [provider] }) { mail in
            await mail.changeAccounts { accounts in
                accounts.passwordProviders = ["mailer"]
                change(&accounts)
            }
        }
    }

    @Test func anAddressOfAnAppPasswordProviderAsksForTheAppPassword() async throws {
        let world = try await world { $0.providers = ["mailer.example": "mailer"] }
        let model = AddAccountModel(app: world.app)
        model.email = "anna@mailer.example"
        #expect(try await model.proceed() == nil)
        #expect(model.appPassword == help)
        #expect(model.hasLookedUp)
        #expect(await world.commands("accounts.signin").isEmpty)
        model.password = "secret"
        let added = try await model.connect()
        #expect(added.address == "anna@mailer.example")
        let sent = await world.commands("accounts.add").first?.params ?? [:]
        #expect(sent["imap"] == nil && sent["smtp"] == nil)
    }

    @Test func anAddressDiscoveredAsAnAppPasswordProvidersAsksForTheAppPassword() async throws {
        let world = try await world { $0.discoveredProvider = "mailer" }
        let model = AddAccountModel(app: world.app)
        model.email = "anna@company.example"
        #expect(try await model.proceed() == nil)
        #expect(model.appPassword == help)
    }

    @Test func anotherAddressAfterwardsIsTheOwnServersAgain() async throws {
        let world = try await world { $0.providers = ["mailer.example": "mailer"] }
        let model = AddAccountModel(app: world.app)
        model.email = "anna@mailer.example"
        _ = try await model.proceed()
        model.email = "anna@example.org"
        #expect(model.appPassword == nil)
    }

    @Test func aRefusedAppPasswordSaysTheProvidersWords() async throws {
        let world = try await world { $0.providers = ["mailer.example": "mailer"] }
        let model = AddAccountModel(app: world.app)
        model.email = "anna@mailer.example"
        _ = try await model.proceed()
        model.password = "wrong"
        do throws(AddAccountError) {
            _ = try await model.connect()
            Issue.record("added")
        } catch {
            #expect(error == .refused)
        }
        #expect(model.refusedText == help.refused)
    }

    @Test func anAppPasswordAccountIsNeverSignedInAgainInTheBrowser() async throws {
        let provider = FakeProvider("mailer", signIn: .appPassword(help))
        let world = try await MailWorld.make(prepare: { $0.modules.providers = [provider] }) { mail in
            let anna = await mail.addAccount("anna@mailer.example")
            await mail.changeAccounts { accounts in
                accounts.change(anna) {
                    $0.provider = "mailer"
                    $0.state = "sign_in_needed"
                }
            }
        }
        let id = try #require(world.app.engineAccounts.first?.id)
        #expect(!world.app.setup.isUnavailable(try #require(world.app.engineAccounts.first)))
        #expect(!world.app.setup.needsSignInAgain(id))
    }

    /// No servers found for an address none claims (mail through a filter first): the offered app
    /// password provider turns the form to its app password, and the add names the provider.
    @Test func anOfferedAppPasswordProviderAddsWithIt() async throws {
        let world = try await world { $0.discovered = ("imap.company.example", "smtp.company.example", true) }
        let model = AddAccountModel(app: world.app)
        model.email = "anna@company.example"
        _ = try await model.proceed()
        #expect(model.offersProviders)
        let provider = try #require(world.app.modules.providers.first)
        model.choose(provider)
        #expect(model.appPassword == help)
        model.providerPassword = "secret"
        _ = try await model.connect()
        let sent = await world.commands("accounts.add").first?.params ?? [:]
        #expect(sent["provider"] == "mailer" && sent["imap"] == nil && sent["smtp"] == nil)
        // Calendars and contacts on, at the provider's addresses (the engine's).
        #expect(sent["calendars"] == nil && sent["contacts"] == nil && sent["caldav"] == nil && sent["carddav"] == nil)
    }

    /// An offered provider chosen by mistake (#142): going back gives the own server's form as the
    /// owner left it, and Connect adds the account on the own server, not the provider.
    @Test func goingBackFromAnOfferedProviderGivesTheOwnServerAgain() async throws {
        let world = try await world { $0.discovered = ("imap.company.example", "smtp.company.example", true) }
        let model = AddAccountModel(app: world.app)
        model.email = "anna@company.example"
        _ = try await model.proceed()
        model.calDAV = "https://dav.company.example/cal/"
        model.contactsOn = false
        model.password = "secret"
        model.choose(try #require(world.app.modules.providers.first))
        #expect(model.isOnOfferedProvider)
        model.providerPassword = "app password"
        model.leaveOfferedProvider()
        #expect(!model.isOnOfferedProvider)
        #expect(model.appPassword == nil)
        #expect(model.offersProviders)
        #expect(model.calDAV == "https://dav.company.example/cal/" && model.calendarOn && !model.contactsOn)
        _ = try await model.connect()
        let sent = await world.commands("accounts.add").first?.params ?? [:]
        #expect(sent["provider"] == nil && sent["caldav"] == "https://dav.company.example/cal/")
        // The app password typed on the step never goes to the own server.
        #expect(sent["password"] == "secret")
    }

    /// The own server's form filled in first: the offered provider's step adds with its app
    /// password alone, and nothing of the form below it (#142).
    @Test func anOfferedProviderGetsNothingOfTheOwnServersForm() async throws {
        let world = try await world { $0.discovered = ("imap.company.example", "smtp.company.example", true) }
        let model = AddAccountModel(app: world.app)
        model.email = "anna@company.example"
        _ = try await model.proceed()
        model.user = "anna.admin"
        model.password = "own server's"
        model.calDAV = "https://dav.company.example/cal/"
        model.choose(try #require(world.app.modules.providers.first))
        #expect(model.typedPassword.isEmpty)
        model.providerPassword = "secret"
        _ = try await model.connect()
        let sent = await world.commands("accounts.add").first?.params ?? [:]
        #expect(sent["provider"] == "mailer" && sent["password"] == "secret")
        #expect(sent["user"] == nil && sent["caldav"] == nil && sent["carddav"] == nil)
    }

    /// The own server's lookup failed outright: the offered provider still adds the account.
    @Test func anOfferedAppPasswordProviderAddsWhenTheLookupFailed() async throws {
        let world = try await world { $0.failing["accounts.discover"] = "server_failed" }
        let model = AddAccountModel(app: world.app)
        model.email = "anna@company.example"
        _ = try await model.proceed()
        #expect(model.offersProviders)
        model.choose(try #require(world.app.modules.providers.first))
        model.providerPassword = "secret"
        let added = try await model.connect()
        #expect(added.address == "anna@company.example")
    }
}
