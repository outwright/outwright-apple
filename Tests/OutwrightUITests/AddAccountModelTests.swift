// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Synchronization
import Testing

@testable import OutwrightUI

/// Add account's form on the engine: the servers the engine finds for the address fill it in
/// (`accounts.discover`), Connect adds the account (`accounts.add`) once the servers take the
/// password, and servers the engine found outside the domain are asked about first. Finding the
/// servers, the calendars and the contacts, and checking them, is the engine's (Go:
/// TestDiscoverGivesTheDomainsServers, TestDiscoveryUsesSRVThenTheUsualNames,
/// TestTheWellKnownAddressOnTheDomainIsUsed, TestAnOutsideDomainAddAsksTheOwnerAgain,
/// TestAWrongPasswordAddsNothing, TestAnAccountIsAddedWithItsGivenDAVAddresses,
/// TestADAVServerThatCannotBeAskedNeverFailsTheAdd, TestAnAccountIsAddedWithTheUserNameGiven).
@MainActor @Suite struct AddAccountModelTests {
    private func world(_ change: @escaping @Sendable (inout FakeAccounts) -> Void = { _ in }) async throws -> MailWorld {
        try await MailWorld.make { mail in await mail.changeAccounts(change) }
    }

    private func filled(_ world: MailWorld, _ email: String = "jk@example.org") async -> AddAccountModel {
        let model = AddAccountModel(app: world.app)
        model.email = email
        await model.discover()
        model.password = "secret"
        return model
    }

    @Test func discoverFillsServers() async throws {
        let world = try await world { $0.discovered = ("mail.example.org", "smtp.example.org", false) }
        let model = await filled(world)
        #expect(model.imap == EngineServer(host: "mail.example.org", port: 993, security: "tls"))
        #expect(model.smtp == EngineServer(host: "smtp.example.org", port: 465, security: "tls"))
        #expect(model.user == "jk@example.org")
        #expect(!model.discoveryFailed)
        #expect(await world.commands("accounts.discover").map { $0.params["email"] } == ["jk@example.org"])
    }

    @Test func aGuessIsReportedAsNotFound() async throws {
        let world = try await world { $0.discovered = ("imap.example.org", "smtp.example.org", true) }
        let model = await filled(world)
        #expect(model.discoveryFailed)
    }

    @Test func editingTheAddressAfterLookupLooksItUpAgain() async throws {
        let model = AddAccountModel(app: try await world().app)
        model.email = "jk@example.org"
        #expect(!model.hasLookedUp)
        await model.discover()
        #expect(model.hasLookedUp)
        model.email = "jk@example.org"
        #expect(model.hasLookedUp)
        model.email = "jk@example.net"
        #expect(!model.hasLookedUp)
    }

    @Test func editingTheAddressTakesBackWhatWasFilledInForTheOldOne() async throws {
        let world = try await world { $0.outsideHosts = ["imap.elsewhere.example"] }
        let model = await filled(world, "a@example.org")
        await #expect(throws: AddAccountError.serversNotConfirmed) { _ = try await model.connect() }
        model.confirmServers()
        #expect(model.user == "a@example.org")
        model.email = "b@example.net"
        #expect(model.hostsToConfirm.isEmpty)
        await model.discover()
        #expect(model.user == "b@example.net")
    }

    /// Servers found for the old address, outside its domain, never go with the password for a new
    /// one: the changed address has no servers until it is looked up.
    @Test func testChangedAddressForgetsFoundServers() async throws {
        let world = try await world {
            $0.discovered = ("imap.provider.example", "smtp.provider.example", false)
            $0.discoveredDAV = (calDAV: "https://cal.provider.example/dav/", cardDAV: nil)
            $0.discoveredOutside = ["imap.provider.example", "smtp.provider.example", "cal.provider.example"]
        }
        let model = await filled(world, "a@example.org")
        model.imap?.port = 1993
        model.email = "b@example.net"
        model.password = "secret"
        #expect(model.imap == nil && model.smtp == nil)
        #expect(model.calDAV.isEmpty)
        await #expect(throws: AddAccountError.incomplete) { _ = try await model.connect() }
        #expect(await world.commands("accounts.add").isEmpty)
    }

    @Test func aUserNameTypedByTheOwnerSurvivesEditingTheAddress() async throws {
        let model = AddAccountModel(app: try await world().app)
        model.email = "a@example.org"
        model.user = "ann"
        await model.discover()
        model.email = "b@example.net"
        await model.discover()
        #expect(model.user == "ann")
    }

    @Test func wrongPasswordAddsNothing() async throws {
        let world = try await world()
        let model = await filled(world)
        model.password = "not-the-password"
        await #expect(throws: AddAccountError.refused) { _ = try await model.connect() }
        #expect(world.app.engineAccounts.isEmpty)
    }

    @Test func connectAddsTheAccountWithWhatTheFormHolds() async throws {
        let world = try await world()
        let model = await filled(world)
        model.name = "Göran"
        model.user = "jk"
        let account = try await model.connect()
        let add = try #require(await world.commands("accounts.add").first)
        #expect(add.params["email"] == "jk@example.org")
        #expect(add.params["sender_name"] == "Göran")
        #expect(add.params["user"] == "jk")
        #expect(add.params["password"] == "secret")
        // The servers as found: the engine finds them again, and asks about any outside the domain.
        #expect(add.params["imap"] == nil && add.params["smtp"] == nil)
        #expect(account.address == "jk@example.org")
        #expect(model.password.isEmpty)
    }

    @Test func serversTheOwnerChangedAreGivenAsTyped() async throws {
        let world = try await world()
        let model = await filled(world)
        model.imap?.port = 1993
        model.imap?.security = "starttls"
        _ = try await model.connect()
        let add = try #require(await world.commands("accounts.add").first)
        #expect(add.params["imap"] == "imap.example.org:1993/starttls")
        #expect(add.params["smtp"] == "smtp.example.org:465/tls")
    }

    /// Servers outside the domain are the owner's choice first; the yes adds with it.
    @Test func serversOutsideTheDomainAreAskedFirst() async throws {
        let world = try await world { $0.outsideHosts = ["imap.host.example"] }
        let model = await filled(world)
        await #expect(throws: AddAccountError.serversNotConfirmed) { _ = try await model.connect() }
        #expect(model.hostsToConfirm == ["imap.host.example"])
        #expect(model.needsServerConfirmation)
        await #expect(throws: AddAccountError.serversNotConfirmed) { _ = try await model.connect() }
        model.confirmServers()
        #expect(!model.needsServerConfirmation)
        _ = try await model.connect()
        let adds = await world.commands("accounts.add")
        #expect(adds.count == 2)
        #expect(await world.mail.accountsFake.list.count == 1)
    }

    /// The form redraws when the servers are confirmed: the question goes and Connect opens at once (#57).
    @Test func confirmingTheServersRedrawsWhatReadsThem() async throws {
        let world = try await world { $0.outsideHosts = ["imap.host.example"] }
        let model = await filled(world)
        await #expect(throws: AddAccountError.serversNotConfirmed) { _ = try await model.connect() }
        let changed = Mutex(false)
        withObservationTracking {
            _ = model.needsServerConfirmation
        } onChange: {
            changed.withLock { $0 = true }
        }
        model.confirmServers()
        #expect(changed.withLock { $0 })
    }

    @Test func anAddressAlreadyAddedIsRefused() async throws {
        let world = try await MailWorld.make { mail in await mail.addAccount("jk@example.org") }
        let model = await filled(world, "JK@example.org")
        await #expect(throws: AddAccountError.alreadyAdded) { _ = try await model.connect() }
        #expect(await world.commands("accounts.add").isEmpty)
    }

    @Test func typedDAVAddressesGoWithTheAdd() async throws {
        let world = try await world()
        let model = await filled(world)
        model.calDAV = " https://dav.example.org/cal/ "
        #expect(model.calendarOn, "an address typed into the empty field switches the side on")
        model.cardDAV = ""
        _ = try await model.connect()
        let add = try #require(await world.commands("accounts.add").first)
        #expect(add.params["caldav"] == "https://dav.example.org/cal/")
        #expect(add.params["calendars"] == nil)
        // Nothing found and left off: off from the start.
        #expect(add.params["carddav"] == nil)
        #expect(add.params["contacts"] == "no")
    }

    // MARK: - Calendars and contacts found at the lookup (main's AddAccountModel)

    @Test func whatTheLookupFindsIsFilledInAndSwitchedOn() async throws {
        let world = try await world {
            $0.discoveredDAV = (calDAV: "https://cal.example.org/dav/", cardDAV: "https://dav.example.org/dav/")
        }
        let model = await filled(world)
        #expect(model.calDAV == "https://cal.example.org/dav/")
        #expect(model.cardDAV == "https://dav.example.org/dav/")
        #expect(model.calendarOn && model.contactsOn)
        #expect(!model.needsServerConfirmation)
        _ = try await model.connect()
        let add = try #require(await world.commands("accounts.add").first)
        #expect(add.params["caldav"] == "https://cal.example.org/dav/")
        #expect(add.params["carddav"] == "https://dav.example.org/dav/")
        #expect(add.params["calendars"] == nil && add.params["contacts"] == nil)
    }

    @Test func nothingFoundIsSwitchedOffAndAddedOff() async throws {
        let world = try await world()
        let model = await filled(world)
        #expect(!model.calendarOn && !model.contactsOn)
        _ = try await model.connect()
        let add = try #require(await world.commands("accounts.add").first)
        #expect(add.params["calendars"] == "no" && add.params["contacts"] == "no")
    }

    // Switched on with nothing to fill in: the engine looks for one.
    @Test func switchedOnBlankWhereNothingWasFoundLetsTheEngineLook() async throws {
        let world = try await world()
        let model = await filled(world)
        model.contactsOn = true
        _ = try await model.connect()
        let add = try #require(await world.commands("accounts.add").first)
        #expect(add.params["contacts"] == nil && add.params["carddav"] == nil)
    }

    @Test func aFoundAddressBlankedIsAddedOff() async throws {
        let world = try await world { $0.discoveredDAV = (calDAV: "https://example.org/dav/", cardDAV: nil) }
        let model = await filled(world)
        model.calDAV = " "
        _ = try await model.connect()
        let add = try #require(await world.commands("accounts.add").first)
        #expect(add.params["caldav"] == nil)
        #expect(add.params["calendars"] == "no")
    }

    @Test func aSwitchTurnedOffKeepsTheAddressAndAddsItOff() async throws {
        let world = try await world { $0.discoveredDAV = (calDAV: "https://example.org/dav/", cardDAV: nil) }
        let model = await filled(world)
        model.calendarOn = false
        _ = try await model.connect()
        let add = try #require(await world.commands("accounts.add").first)
        #expect(add.params["caldav"] == "https://example.org/dav/")
        #expect(add.params["calendars"] == "no")
    }

    /// An address found outside the domain is asked about at Connect, before anything goes to the
    /// engine (so no password goes anywhere), while the field still names its host.
    @Test func anOffDomainAddressIsAskedAboutAtConnect() async throws {
        let world = try await world {
            $0.discoveredDAV = (calDAV: nil, cardDAV: "https://dav.provider.example/dav/")
            $0.discoveredOutside = ["dav.provider.example"]
        }
        let model = await filled(world)
        #expect(model.cardDAV == "https://dav.provider.example/dav/")
        #expect(model.hostsToConfirm == ["dav.provider.example"])
        await #expect(throws: AddAccountError.serversNotConfirmed) { _ = try await model.connect() }
        #expect(await world.commands("accounts.add").isEmpty)

        model.cardDAV = "https://contacts.example.org/"
        #expect(!model.needsServerConfirmation)
        model.cardDAV = "https://DAV.provider.example/other/"
        #expect(model.needsServerConfirmation)
        model.confirmServers()
        #expect(!model.needsServerConfirmation)
        _ = try await model.connect()
        let adds = await world.commands("accounts.add")
        #expect(adds.count == 1)
        #expect(adds.first?.params["carddav"] == "https://DAV.provider.example/other/")
    }

    /// Mail servers the lookup found outside the domain are asked about at Connect too, in the
    /// same question, before the add.
    @Test func mailServersFoundOutsideTheDomainAreAskedWithTheAddresses() async throws {
        let world = try await world {
            $0.discovered = ("imap.provider.example", "smtp.example.org", false)
            $0.discoveredDAV = (calDAV: "https://cal.provider.example/dav/", cardDAV: nil)
            $0.discoveredOutside = ["imap.provider.example", "cal.provider.example"]
        }
        let model = await filled(world)
        await #expect(throws: AddAccountError.serversNotConfirmed) { _ = try await model.connect() }
        #expect(Set(model.hostsToConfirm) == ["imap.provider.example", "cal.provider.example"])
        #expect(await world.commands("accounts.add").isEmpty)
        model.confirmServers()
        _ = try await model.connect()
        #expect(await world.commands("accounts.add").count == 1)
    }

    @Test func anOffDomainAddressSwitchedOffIsNeitherAskedNorKept() async throws {
        let world = try await world {
            $0.discoveredDAV = (calDAV: "https://cal.provider.example/dav/", cardDAV: nil)
            $0.discoveredOutside = ["cal.provider.example"]
        }
        let model = await filled(world)
        #expect(model.needsServerConfirmation)
        model.calendarOn = false
        #expect(!model.needsServerConfirmation)
        _ = try await model.connect()
        let add = try #require(await world.commands("accounts.add").first)
        #expect(add.params["caldav"] == nil)
        #expect(add.params["calendars"] == "no")
    }

    // MARK: What the first screen offers

    private func providerWorld(
        _ change: @escaping @Sendable (inout FakeAccounts) -> Void = { _ in },
        _ build: @escaping (FakeMailEngine) async -> Void = { _ in }
    ) async throws -> MailWorld {
        try await MailWorld.make(prepare: { $0.modules.providers = [FakeProvider("stub")] }) { mail in
            await mail.changeAccounts { accounts in
                accounts.providers = ["stub.example": "stub"]
                change(&accounts)
            }
            await build(mail)
        }
    }

    /// The first screen is the address alone: no provider is offered before Continue.
    @Test func testTheFirstScreenOffersNoProvider() async throws {
        let model = AddAccountModel(app: try await providerWorld().app)
        #expect(!model.offersProviders)
        model.email = "anna@example.org"
        #expect(!model.offersProviders)
    }

    /// Continue with an address a provider claims goes to that provider's sign-in with the address,
    /// and the own server is never looked up.
    @Test func testAClaimedAddressGoesToItsProvider() async throws {
        let world = try await providerWorld()
        let model = AddAccountModel(app: world.app)
        model.email = "anna@stub.example"
        let added = try await model.proceed()
        #expect(added?.provider == "stub")
        #expect(await world.commands("accounts.signin").first?.params == ["email": "anna@stub.example", "provider": "stub"])
        #expect(await world.commands("accounts.discover").isEmpty)
        #expect(!model.hasLookedUp)
        #expect(!model.offersProviders)
    }

    /// A sign-in the owner cancelled leaves the first screen as it was: nothing more is offered.
    @Test func testACancelledSignInOffersNothing() async throws {
        let world = try await providerWorld({ _ in }, { mail in await mail.fail("accounts.signin", code: "cancelled") })
        let model = AddAccountModel(app: world.app)
        model.email = "anna@stub.example"
        await #expect(throws: ProviderSignInError.cancelled) { _ = try await model.proceed() }
        #expect(!model.hasLookedUp)
        #expect(!model.offersProviders)
        #expect(await world.commands("accounts.discover").isEmpty)
    }

    /// An address no provider claims is looked up; when no server is found, the providers are
    /// offered, and one signs in with the typed address. Servers found offer none.
    @Test func testAnUnclaimedAddressWhoseLookupFailsOffersTheProviders() async throws {
        let world = try await providerWorld { $0.discovered = ("imap.example.org", "smtp.example.org", true) }
        let model = AddAccountModel(app: world.app)
        model.email = "anna@example.org"
        #expect(try await model.proceed() == nil)
        #expect(model.hasLookedUp)
        #expect(model.offersProviders)
        let added = try await model.signIn(with: FakeProvider("stub"))
        #expect(added.provider == "stub")
        #expect(await world.commands("accounts.signin").first?.params == ["email": "anna@example.org", "provider": "stub"])

        let found = try await providerWorld()
        let other = AddAccountModel(app: found.app)
        other.email = "anna@example.org"
        #expect(try await other.proceed() == nil)
        #expect(other.hasLookedUp)
        #expect(!other.offersProviders)
    }
}
