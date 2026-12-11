// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import Testing

@testable import OutwrightUI

/// What Settings reads from the engine: a read that fails is told apart from an empty answer.
@MainActor @Suite struct SettingsReadsTests {
    private func world() async throws -> MailWorld {
        try await MailWorld.make { mail in await mail.addAccount("anna@example.org") }
    }

    @Test func calendarsThatCannotBeReadAreNotNone() async throws {
        let world = try await world()
        #expect(await world.app.settings.readSubscriptions() != nil)
        #expect(await world.app.settings.writableCalendars() != nil)
        await world.mail.fail("calendar.list")
        #expect(await world.app.settings.readSubscriptions() == nil)
        #expect(await world.app.settings.writableCalendars() == nil)
    }

    /// The account's addresses from an engine that answers them, or fails to.
    private func addresses(failing: Bool) async throws -> SenderAddressesModel {
        let engine = ScriptedEngine { request, _ in
            switch request.command {
            case "accounts.addresses":
                failing ? [ScriptedEngine.error("server_failed")]
                    : [ScriptedEngine.result(.object(["addresses": .array([])]))]
            default:
                [ScriptedEngine.result(.object(["addresses": .array([]), "fromServer": .bool(false)]))]
            }
        }
        let client = EngineClient(connection: engine, name: "test", version: "1")
        _ = try await client.start()
        let model = SenderAddressesModel(account: "a1", client: client)
        await model.load()
        return model
    }

    @Test func addressesThatCannotBeReadAreNotNone() async throws {
        #expect(try await addresses(failing: true).readFailed)
        #expect(try await !addresses(failing: false).readFailed)
    }

    @Test func syncSettingsThatCannotBeReadAreTold() async throws {
        let world = try await world()
        await world.engine.setSettingsScript { _ in ScriptedEngine.settingsRefusal("server_failed") }
        let settings = MailSyncSettings(app: world.app)
        await settings.load()
        #expect(settings.readFailed)
    }
}
