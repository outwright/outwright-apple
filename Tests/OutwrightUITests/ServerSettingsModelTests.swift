// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// The server settings screen's CardDAV and CalDAV addresses: what is saved (both in one change), when
/// the engine asks first (a blanked one loses unsent changes), and what Back and the answers do.
@MainActor @Suite struct ServerSettingsModelTests {
    private func world(
        _ change: @escaping @Sendable (inout FakeAccounts.Account) -> Void = {
            $0.cardDAV = "https://dav.example.org/card/"
            $0.calDAV = "https://dav.example.org/cal/"
        }
    ) async throws -> (MailWorld, ServerSettingsModel) {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.change(id, change) }
        }
        await world.app.reloadAccountDetails()
        let account = try #require(world.app.engineAccounts.first { $0.id == anna })
        return (world, ServerSettingsModel(app: world.app, account: account))
    }

    private func sets(_ world: MailWorld) async -> [[String: String]] {
        await world.commands("accounts.set").map(\.params)
    }

    /// The sides each saved change named, in order.
    private func sides(_ world: MailWorld) async -> [[String]] {
        await sets(world).map { set in ["calendars", "contacts"].filter { set[$0 == "calendars" ? "caldav" : "carddav"] != nil } }
    }

    private func unsent(_ world: MailWorld, _ id: String, events: Int = 0, contacts: Int = 0) async {
        await world.mail.changeAccounts { $0.unsent[id] = (events, contacts) }
    }

    @Test func theFieldsOpenWithTheStoredAddresses() async throws {
        let (_, model) = try await world()
        #expect(model.cardDAV == "https://dav.example.org/card/")
        #expect(model.calDAV == "https://dav.example.org/cal/")
        #expect(!model.isBlanking)
    }

    @Test func anUnchangedAddressIsNotSaved() async throws {
        let (world, model) = try await world()
        model.cardDAV = "  https://dav.example.org/card/ "
        #expect(await model.saveCardDAV() == false)
        #expect(await sets(world).isEmpty)
    }

    @Test func aChangedAddressIsSavedTrimmed() async throws {
        let (world, model) = try await world()
        model.calDAV = " https://dav.example.org/other/ "
        #expect(await model.saveCalDAV() == false)
        #expect(await sets(world).map { $0["caldav"] ?? $0["carddav"] } == ["https://dav.example.org/other/"])
        #expect(model.storedCalDAV == "https://dav.example.org/other/")
    }

    @Test func blankingWithNothingUnsentSavesAtOnce() async throws {
        let (world, model) = try await world()
        model.cardDAV = "  "
        #expect(model.isBlanking)
        #expect(await model.saveCardDAV() == false)
        #expect(!model.isConfirmingCardDAVOff)
        #expect(await sets(world).map { $0["caldav"] ?? $0["carddav"] } == [""])
    }

    /// Both addresses changed go to the engine in one change.
    @Test func bothAddressesAreSavedTogether() async throws {
        let (world, model) = try await world()
        model.cardDAV = "https://dav.example.org/card2/"
        model.calDAV = "https://dav.example.org/cal2/"
        #expect(await model.saveCalDAV() == false)
        #expect(await sides(world) == [["calendars", "contacts"]])
    }

    @Test func blankingWithUnsentChangesAsksAndSavesNothing() async throws {
        let (world, model) = try await world()
        let id = model.account.id
        await unsent(world, id, contacts: 4)
        model.cardDAV = ""
        #expect(await model.saveCardDAV() == true)
        #expect(model.isConfirmingCardDAVOff)
        #expect(model.unsentContacts == 4)
        #expect(world.app.accountDetails[id]?.contacts.address == "https://dav.example.org/card/")

        #expect(await model.confirmOff(.contacts) == false)
        #expect(world.app.accountDetails[id]?.contacts.isOff == true)
    }

    @Test func noToTheQuestionPutsTheStoredAddressBack() async throws {
        let (world, model) = try await world()
        let id = model.account.id
        await unsent(world, id, events: 2)
        model.calDAV = ""
        #expect(await model.saveCalDAV() == true)
        #expect(model.unsentEvents == 2)
        model.cancelOff(.calendars)
        #expect(model.calDAV == "https://dav.example.org/cal/")
        #expect(!model.isBlanking)
        #expect(world.app.accountDetails[id]?.calendars.address == "https://dav.example.org/cal/")
    }

    /// Back asks one question at a time: the contacts', then the calendar's; a yes to the last
    /// leaves the screen.
    @Test func backAsksEachSideInTurnAndLeavesAfterTheLastYes() async throws {
        let (world, model) = try await world()
        let id = model.account.id
        await unsent(world, id, events: 1, contacts: 1)
        model.cardDAV = ""
        model.calDAV = ""

        #expect(await model.leave() == false)
        #expect(model.isConfirmingCardDAVOff)
        #expect(!model.isConfirmingCalDAVOff)

        #expect(await model.confirmOff(.contacts) == false)
        #expect(model.isConfirmingCalDAVOff)

        #expect(await model.confirmOff(.calendars) == true)
        let details = world.app.accountDetails[id]
        #expect(details?.contacts.isOff == true && details?.calendars.isOff == true)
    }

    @Test func backWithNothingToAskLeavesAtOnce() async throws {
        let (world, model) = try await world()
        model.cardDAV = ""
        #expect(await model.leave() == true)
        #expect(await sides(world) == [["contacts"]])
    }

    @Test func aNoAfterBackStaysOnTheScreen() async throws {
        let (world, model) = try await world()
        let id = model.account.id
        await unsent(world, id, contacts: 1)
        model.cardDAV = ""
        #expect(await model.leave() == false)
        model.cancelOff(.contacts)
        // Return later, with the contacts' changes gone: nothing leaves the screen.
        await unsent(world, id)
        model.cardDAV = ""
        #expect(await model.saveCardDAV() == false)
        #expect(await model.confirmOff(.calendars) == false)
    }

    /// Leaving another way (Quit, a swipe) asks nothing: a change the engine would ask about (a blank
    /// address with unsent changes) is not saved, and the address stays.
    @Test func leavingOtherwiseKeepsABlankThatWouldAsk() async throws {
        let (world, model) = try await world()
        let id = model.account.id
        await unsent(world, id, contacts: 3)
        model.cardDAV = ""
        await model.keepOnLeaving()
        #expect(!model.isConfirmingCardDAVOff)
        #expect(world.app.accountDetails[id]?.contacts.address == "https://dav.example.org/card/")
        model.cardDAV = "https://dav.example.org/card/"
        model.calDAV = "https://dav.example.org/new/"
        await model.keepOnLeaving()
        #expect(world.app.accountDetails[id]?.calendars.address == "https://dav.example.org/new/")
    }

    @Test func anAddressTheEngineRefusesIsSaidSo() async throws {
        let (world, model) = try await world()
        await world.mail.fail("accounts.set")
        model.cardDAV = "https://dav.example.org/moved/"
        #expect(await model.saveCardDAV() == false)
        #expect(model.notSaved)
    }

    @Test func aNewStoredAddressShowsUnlessTheOwnerTypedAnother() async throws {
        let (_, model) = try await world()
        model.storedChanged(.contacts, from: "https://dav.example.org/card/", to: "https://found.example.org/")
        #expect(model.cardDAV == "https://found.example.org/")
        model.calDAV = "https://typed.example.org/"
        model.storedChanged(.calendars, from: "https://dav.example.org/cal/", to: "https://found.example.org/")
        #expect(model.calDAV == "https://typed.example.org/")
    }

    /// "Use JMAP" is there only while the server offers JMAP, on until the owner turns it off; the
    /// owner's switch goes to the engine.
    @Test func testUseJMAPShownOnlyWhenOffered() async throws {
        let (_, unoffered) = try await world()
        #expect(!unoffered.showsUseJMAP)
        let (world, model) = try await world { $0.jmapOffered = true }
        #expect(model.showsUseJMAP)
        #expect(model.useJMAP)
        await model.chooseUseJMAP(false).value
        #expect(await sets(world).map { $0["use_jmap"] } == ["no"])
        #expect(!model.useJMAP)
        #expect(model.showsUseJMAP)
    }

    /// The owner's "Use JMAP" shows at once, before the engine has answered, and stays.
    @Test func theOwnersUseJMAPShowsAtOnce() async throws {
        let (_, model) = try await world { $0.jmapOffered = true }
        let sent = model.chooseUseJMAP(false)
        #expect(!model.useJMAP)
        await sent.value
        #expect(!model.useJMAP)
    }

    /// A "Use JMAP" the engine refuses goes back to what it keeps, and is said so.
    @Test func aUseJMAPTheEngineRefusesGoesBack() async throws {
        let (world, model) = try await world { $0.jmapOffered = true }
        await world.mail.fail("accounts.set")
        let sent = model.chooseUseJMAP(false)
        #expect(!model.useJMAP)
        await sent.value
        #expect(model.useJMAP)
        #expect(model.notSaved)
    }

    @Test func blankingIsOnlyWhereAnAddressIsStored() {
        #expect(ServerSettingsModel.isBlanking(" \n", "https://dav.example.org/"))
        #expect(!ServerSettingsModel.isBlanking("", ""))
        #expect(!ServerSettingsModel.isBlanking("https://dav.example.org/", "https://dav.example.org/"))
    }
}
