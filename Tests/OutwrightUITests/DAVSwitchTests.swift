// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// The account's Sync calendar and Sync contacts switches, and the answer to an address found
/// outside the domain: what goes to the engine, and when the owner is asked first.
@MainActor @Suite struct DAVSwitchTests {
    private func world(
        _ change: @escaping @Sendable (inout FakeAccounts.Account) -> Void = { _ in }
    ) async throws -> (MailWorld, String) {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.change(id, change) }
        }
        await world.app.reloadAccountDetails()
        return (world, anna)
    }

    private func switched(_ world: MailWorld) async -> [String] {
        await world.engine.settingsRequests
            .filter { $0["operation"]?.string == "settings.set" && $0["key"]?.string != "default_signature" }
            .compactMap { $0["key"]?.string }
    }

    @Test func offWithNothingUnsentTurnsOffAtOnce() async throws {
        let (world, anna) = try await world()
        #expect(await world.app.settings.switchDAV(.calendars, on: false, for: anna) == .done)
        #expect(await switched(world) == ["caldav.\(anna)"])
        #expect(await world.commands("sync.refresh").isEmpty)
    }

    @Test func offWithUnsentChangesAsksAndChangesNothing() async throws {
        let (world, anna) = try await world()
        await world.mail.changeContacts { $0.pending[anna] = 2 }
        #expect(await world.app.settings.switchDAV(.contacts, on: false, for: anna) == .asks(unsent: 2))
        #expect(await switched(world).isEmpty)

        #expect(await world.app.settings.switchDAV(.contacts, on: false, for: anna, confirmed: true) == .done)
        #expect(await switched(world) == ["carddav.\(anna)"])
    }

    /// Unsent changes that cannot be counted are not taken as none: nothing is turned off unasked.
    @Test func offWhenTheUnsentChangesCannotBeCountedTurnsNothingOff() async throws {
        let (world, anna) = try await world()
        await world.mail.fail("calendar.pending")
        #expect(await world.app.settings.switchDAV(.calendars, on: false, for: anna) == .notSaved)
        #expect(await switched(world).isEmpty)
    }

    @Test func onSyncsThatSideAtOnce() async throws {
        let (world, anna) = try await world()
        #expect(await world.app.settings.switchDAV(.calendars, on: true, for: anna) == .done)
        let refresh = try #require(await world.commands("sync.refresh").last)
        #expect(refresh.params == ["area": "calendars", "account": anna])
    }

    @Test func aSwitchTheEngineRefusesIsNotSaved() async throws {
        let (world, anna) = try await world()
        await world.mail.changeAccounts { $0.refusedSettings["carddav.\(anna)"] = "accounts_failed" }
        #expect(await world.app.settings.switchDAV(.contacts, on: true, for: anna) == .notSaved)
        #expect(await world.commands("sync.refresh").isEmpty)
    }

    @Test func aYesToAFoundAddressSyncsAndANoDoesNot() async throws {
        let (world, anna) = try await world {
            $0.calDAVWaiting = "https://cal.elsewhere.example/"
            $0.cardDAVWaiting = "https://dav.elsewhere.example/"
        }
        #expect(await world.app.settings.answerFoundDAVAddress(.calendars, yes: true, for: anna))
        #expect(await world.commands("sync.refresh").map { $0.params["area"] } == ["calendars"])
        #expect(await world.app.settings.answerFoundDAVAddress(.contacts, yes: false, for: anna))
        #expect(await world.commands("sync.refresh").count == 1)
        #expect(world.app.accountDetails[anna]?.calendars.address == "https://cal.elsewhere.example/")
    }

    @Test func anAnswerTheEngineRefusesIsNotKept() async throws {
        let (world, anna) = try await world { $0.calDAVWaiting = "https://cal.elsewhere.example/" }
        await world.mail.fail("accounts.dav_confirm")
        #expect(await !world.app.settings.answerFoundDAVAddress(.calendars, yes: true, for: anna))
        #expect(await world.commands("sync.refresh").isEmpty)
    }
}
