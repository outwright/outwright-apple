// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// What a settings page keeps as it closes: a change the engine refuses is told where the owner now
/// is (`SettingsModel.notSaved`), never dropped with the page.
@MainActor @Suite struct SavedOnLeavingTests {
    private func world() async throws -> (MailWorld, EngineAccount) {
        var anna = ""
        let world = try await MailWorld.make { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { $0.change(id) { $0.cardDAV = "https://dav.example.org/card/" } }
        }
        await world.app.reloadAccountDetails()
        let account = try #require(world.app.engineAccounts.first { $0.id == anna })
        return (world, account)
    }

    /// Waits for every save made as a page closed.
    private func saved(_ app: AppModel) async {
        for save in app.closingSaves { await save.value }
    }

    @Test func aSignatureTheEngineRefusesIsTold() async throws {
        let (world, account) = try await world()
        let id = account.id
        await world.mail.changeAccounts {
            $0.settings["signature.\(id)"] = .string("A")
            $0.refusedSettings["signature.\(id)"] = "server_failed"
        }
        let draft = SignatureDraft(app: world.app)
        draft.account = id
        await draft.load()
        #expect(draft.read == "A")
        draft.text = "Anna"
        draft.save(id)
        await saved(world.app)
        #expect(world.app.settings.notSaved)
    }

    @Test func aSignatureTheEngineRefusedIsSavedAgainAsThePageCloses() async throws {
        let (world, account) = try await world()
        let id = account.id
        await world.mail.changeAccounts {
            $0.settings["signature.\(id)"] = .string("A")
            $0.refusedSettings["signature.\(id)"] = "server_failed"
        }
        let draft = SignatureDraft(app: world.app)
        draft.account = id
        await draft.load()
        draft.text = "Anna"
        draft.save(id)
        await saved(world.app)
        await world.mail.changeAccounts { $0.refusedSettings["signature.\(id)"] = nil }
        draft.save(id)
        await saved(world.app)
        let kept = await world.mail.changeAccounts { $0.settings["signature.\(id)"] }
        #expect(kept == .string("Anna"))
        #expect(draft.read == "Anna")
    }

    @Test func namesTheEngineRefuseAreTold() async throws {
        let (world, account) = try await world()
        await world.mail.fail("accounts.set")
        world.app.settings.keepNames(account.id, AccountNames(name: "Work"))
        await saved(world.app)
        #expect(world.app.settings.notSaved)
    }

    @Test func savedNamesTellNothing() async throws {
        let (world, account) = try await world()
        world.app.settings.keepNames(account.id, AccountNames(name: "Work"))
        await saved(world.app)
        #expect(!world.app.settings.notSaved)
        #expect(world.app.engineAccounts.first?.name == "Work")
    }

    @Test func anAddressTheEngineRefusesOnLeavingIsTold() async throws {
        let (world, account) = try await world()
        let model = ServerSettingsModel(app: world.app, account: account)
        model.cardDAV = "https://dav.example.org/other/"
        await world.mail.fail("accounts.set")
        await model.keepOnLeaving()
        #expect(world.app.settings.notSaved)
    }

    @Test func aRenamedSubscriptionTheEngineRefusesOnLeavingIsTold() async throws {
        let (world, _) = try await world()
        await world.mail.fail("subscriptions.update")
        let calendar = CalendarRow(id: "cal-1", name: "Holidays", subscribed: true)
        world.app.settings.keepSubscription(calendar, name: "Days off", color: calendar.colorValue)
        await saved(world.app)
        #expect(world.app.settings.notSaved)
    }
}
