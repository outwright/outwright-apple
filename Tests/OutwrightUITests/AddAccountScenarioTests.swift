// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// Adding an account: the first screen, the owner's own server (lookup, password, the servers and
/// the calendars and contacts found, what lies outside the domain, a sign-in on the server's own
/// page) and the providers of the build. Finding the servers and checking them is the engine's.
@MainActor @Suite struct AddAccountScenarioTests {
    private let help = AppPasswordSignIn(
        fieldTitle: "App password", note: "Make one first.", linkTitle: "Open the page",
        page: URL(string: "https://example.org/app-passwords")!, refused: "It didn't take the app password.")

    private func filled(_ world: MailWorld, _ email: String) async -> AddAccountModel {
        let model = AddAccountModel(app: world.app)
        model.email = email
        await model.discover()
        model.password = "secret"
        return model
    }

    private func added(_ world: MailWorld) async throws -> [String: String] {
        try #require(await world.commands("accounts.add").last).params
    }

    @Test(.scenario) func addingAnAccount() async throws {
        let stub = FakeProvider("stub")
        let mailer = FakeProvider("mailer", signIn: .appPassword(help))
        let world = try await MailWorld.make(prepare: { $0.modules.providers = [stub, mailer] }) { mail in
            await mail.changeAccounts {
                $0.providers = ["stub.example": "stub", "mailer.example": "mailer"]
                $0.passwordProviders = ["mailer"]
            }
        }
        defer { world.close() }

        try await step("a claimed address goes to its provider's sign-in and the own server is never looked up") {
            let model = AddAccountModel(app: world.app)
            #expect(!model.offersProviders)
            model.email = "anna@stub.example"
            let account = try await model.proceed()
            #expect(account?.provider == "stub")
            #expect(await world.commands("accounts.signin").map(\.params) == [["email": "anna@stub.example", "provider": "stub"]])
            #expect(await world.commands("accounts.discover").isEmpty)
            #expect(!model.hasLookedUp && !model.offersProviders)
        }
        try await step("a sign-in the owner cancelled leaves the first screen as it was") {
            await world.mail.fail("accounts.signin", code: "cancelled")
            let model = AddAccountModel(app: world.app)
            model.email = "bo@stub.example"
            await #expect(throws: ProviderSignInError.cancelled) { _ = try await model.proceed() }
            #expect(!model.hasLookedUp && !model.offersProviders)
            await world.mail.succeed("accounts.signin")
        }
        try await step("the lookup fills the servers and the user name, and a changed address forgets them") {
            let model = AddAccountModel(app: world.app)
            model.email = "jk@example.org"
            model.user = "jk-typed"
            await model.discover()
            #expect(model.imap == EngineServer(host: "imap.example.org", port: 993, security: "tls"))
            #expect(model.smtp == EngineServer(host: "smtp.example.org", port: 465, security: "tls"))
            #expect(model.user == "jk-typed" && model.hasLookedUp && !model.discoveryFailed)
            model.email = "jk@example.net"
            #expect(!model.hasLookedUp && model.imap == nil && model.smtp == nil)
            #expect(model.formShown, "editing the address keeps the form, never the welcome again")
            model.password = "secret"
            await #expect(throws: AddAccountError.incomplete) { _ = try await model.connect() }
            #expect(await world.commands("accounts.add").isEmpty)
        }
        try await step("a wrong password adds nothing, the right one adds with what the form holds") {
            let model = await filled(world, "jk@example.org")
            model.password = "not-the-password"
            await #expect(throws: AddAccountError.refused) { _ = try await model.connect() }
            #expect(!world.app.engineAccounts.contains { $0.address == "jk@example.org" })
            model.password = "secret"
            model.name = "Göran"
            model.user = "jk"
            model.imap?.port = 1993
            model.imap?.security = "starttls"
            let account = try await model.connect()
            let sent = try await added(world)
            #expect(sent["email"] == "jk@example.org" && sent["sender_name"] == "Göran" && sent["user"] == "jk")
            #expect(sent["imap"] == "imap.example.org:1993/starttls" && sent["smtp"] == "smtp.example.org:465/tls")
            #expect(account.address == "jk@example.org" && model.password.isEmpty)
            await world.app.reloadEngineAccounts()
        }
        try await step("an address already added is refused before anything is sent") {
            let before = await world.commands("accounts.add").count
            let model = await filled(world, "JK@example.org")
            await #expect(throws: AddAccountError.alreadyAdded) { _ = try await model.connect() }
            #expect(await world.commands("accounts.add").count == before)
        }
        try await step("servers outside the domain are asked first, and the yes adds") {
            await world.mail.changeAccounts { $0.outsideHosts = ["imap.host.example"] }
            let model = await filled(world, "out@example.org")
            await #expect(throws: AddAccountError.serversNotConfirmed) { _ = try await model.connect() }
            #expect(model.hostsToConfirm == ["imap.host.example"] && model.needsServerConfirmation)
            model.confirmServers()
            #expect(!model.needsServerConfirmation)
            _ = try await model.connect()
            await world.app.reloadEngineAccounts()
            #expect(world.app.engineAccounts.contains { $0.address == "out@example.org" })
            await world.mail.changeAccounts { $0.outsideHosts = [] }
        }
        try await step("calendars and contacts found are filled in and on, what is not found is added off") {
            await world.mail.changeAccounts {
                $0.discoveredDAV = (calDAV: "https://cal.example.org/dav/", cardDAV: nil)
            }
            let model = await filled(world, "dav@example.org")
            #expect(model.calDAV == "https://cal.example.org/dav/" && model.calendarOn && !model.contactsOn)
            _ = try await model.connect()
            let sent = try await added(world)
            #expect(sent["caldav"] == "https://cal.example.org/dav/" && sent["calendars"] == nil)
            #expect(sent["carddav"] == nil && sent["contacts"] == "no")
            await world.mail.changeAccounts { $0.discoveredDAV = (nil, nil) }
        }
        try await step("an address typed into an empty side switches it on, one blanked or switched off is added off") {
            let typed = await filled(world, "typed@example.org")
            typed.calDAV = " https://dav.example.org/cal/ "
            #expect(typed.calendarOn)
            typed.contactsOn = true
            _ = try await typed.connect()
            var sent = try await added(world)
            #expect(sent["caldav"] == "https://dav.example.org/cal/" && sent["calendars"] == nil)
            #expect(sent["carddav"] == nil && sent["contacts"] == nil, "switched on and blank: the engine looks")

            await world.mail.changeAccounts {
                $0.discoveredDAV = (calDAV: "https://example.org/dav/", cardDAV: nil)
            }
            let blanked = await filled(world, "blank@example.org")
            blanked.calDAV = " "
            _ = try await blanked.connect()
            sent = try await added(world)
            #expect(sent["caldav"] == nil && sent["calendars"] == "no")

            let off = await filled(world, "off@example.org")
            off.calendarOn = false
            _ = try await off.connect()
            sent = try await added(world)
            #expect(sent["caldav"] == "https://example.org/dav/" && sent["calendars"] == "no")
            await world.mail.changeAccounts { $0.discoveredDAV = (nil, nil) }
        }
        try await step("an address found outside the domain is asked about, unless it is switched off or changed") {
            await world.mail.changeAccounts {
                $0.discoveredDAV = (calDAV: nil, cardDAV: "https://dav.provider.example/dav/")
                $0.discoveredOutside = ["dav.provider.example"]
            }
            let model = await filled(world, "far@example.org")
            #expect(model.hostsToConfirm == ["dav.provider.example"])
            let before = await world.commands("accounts.add").count
            await #expect(throws: AddAccountError.serversNotConfirmed) { _ = try await model.connect() }
            #expect(await world.commands("accounts.add").count == before)
            model.cardDAV = "https://contacts.example.org/"
            #expect(!model.needsServerConfirmation)
            model.cardDAV = "https://DAV.provider.example/other/"
            #expect(model.needsServerConfirmation)
            model.contactsOn = false
            #expect(!model.needsServerConfirmation)
            _ = try await model.connect()
            let sent = try await added(world)
            #expect(sent["carddav"] == nil && sent["contacts"] == "no")
            await world.mail.changeAccounts { $0.discoveredDAV = (nil, nil); $0.discoveredOutside = [] }
        }
        try await step("a server with a sign-in page still asks for a password, and the owner may choose its page instead") {
            await world.mail.changeAccounts { $0.discoveredOAuth = true }
            let password = AddAccountModel(app: world.app)
            password.email = "word@example.org"
            await password.discover()
            #expect(password.offersServersPage && !password.usesBrowser && !password.isComplete)
            password.password = "secret"
            _ = try await password.connect()
            #expect((try await added(world))["password"] == "secret")
            #expect(await world.commands("accounts.signin_offer.dismiss").isEmpty)

            let page = AddAccountModel(app: world.app)
            page.email = "page@example.org"
            await page.discover()
            page.name = "Page"
            page.prefersServersPage = true
            #expect(page.usesBrowser && page.isComplete && page.password.isEmpty)
            page.email = "other@example.org"
            await page.discover()
            #expect(!page.prefersServersPage && !page.usesBrowser)
            page.email = "page@example.org"
            await page.discover()
            page.prefersServersPage = true
            let account = try await page.connect()
            #expect(world.app.engineAccounts.first { $0.id == account.id }?.senderName == "Page")
            #expect(await world.commands("accounts.signin").map(\.params).last?["provider"] == "standard")

            await world.mail.changeAccounts { $0.discoveredOAuth = false }
        }
        try await step("a sign-in the owner closed on the server's page adds nothing") {
            await world.mail.changeAccounts { $0.discoveredOAuth = true }
            await world.mail.fail("accounts.signin", code: "cancelled")
            let model = AddAccountModel(app: world.app)
            model.email = "closed@example.org"
            await model.discover()
            model.prefersServersPage = true
            await #expect(throws: AddAccountError.signIn(.cancelled)) { _ = try await model.connect() }
            #expect(!world.app.engineAccounts.contains { $0.address == "closed@example.org" })
            await world.mail.succeed("accounts.signin")
            await world.mail.changeAccounts { $0.discoveredOAuth = false }
        }
        try await step("an address that cannot be found offers the providers, and one signs in with it") {
            await world.mail.changeAccounts { $0.discovered = ("imap.example.org", "smtp.example.org", true) }
            let model = AddAccountModel(app: world.app)
            model.email = "lost@example.org"
            #expect(try await model.proceed() == nil)
            #expect(model.hasLookedUp && model.discoveryFailed && model.offersProviders)
            let account = try await model.signIn(with: stub)
            #expect(account.provider == "stub")
            await world.mail.changeAccounts { $0.discovered = ("imap.example.org", "smtp.example.org", false) }
            let found = AddAccountModel(app: world.app)
            found.email = "found@example.org"
            #expect(try await found.proceed() == nil)
            #expect(found.hasLookedUp && !found.offersProviders)
        }
        try await step("an address of an app-password provider asks for the app password, and a refusal says its words") {
            let model = AddAccountModel(app: world.app)
            model.email = "anna@mailer.example"
            #expect(try await model.proceed() == nil)
            #expect(model.appPassword == help)
            model.password = "wrong"
            await #expect(throws: AddAccountError.refused) { _ = try await model.connect() }
            #expect(model.refusedText == help.refused)
            model.email = "anna@example.org"
            #expect(model.appPassword == nil)
            model.email = "anna@mailer.example"
            _ = try await model.proceed()
            model.password = "secret"
            let account = try await model.connect()
            let sent = try await added(world)
            #expect(account.address == "anna@mailer.example" && sent["imap"] == nil && sent["smtp"] == nil)
        }
        try await step("an offered app-password provider takes only its own password, and going back gives the own server's form") {
            await world.mail.changeAccounts { $0.discovered = ("imap.company.example", "smtp.company.example", true) }
            let model = AddAccountModel(app: world.app)
            model.email = "anna@company.example"
            _ = try await model.proceed()
            #expect(model.offersProviders)
            model.user = "anna.admin"
            model.password = "own server's"
            model.calDAV = "https://dav.company.example/cal/"
            model.contactsOn = false
            model.choose(mailer)
            #expect(model.isOnOfferedProvider && model.appPassword == help && model.typedPassword.isEmpty)
            model.providerPassword = "app password"
            model.leaveOfferedProvider()
            #expect(!model.isOnOfferedProvider && model.appPassword == nil && model.offersProviders)
            #expect(model.calDAV == "https://dav.company.example/cal/" && model.calendarOn && !model.contactsOn)
            model.choose(mailer)
            model.providerPassword = "secret"
            _ = try await model.connect()
            let sent = try await added(world)
            #expect(sent["provider"] == "mailer" && sent["password"] == "secret")
            #expect(sent["user"] == nil && sent["caldav"] == nil && sent["imap"] == nil)
        }
    }
}
