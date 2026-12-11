// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Testing

@testable import OutwrightUI

/// How a restore reaches the phone's Contacts through the app: the accounts that came with saving
/// to the phone keep it on, access is the phone's to give, and turning it off is for those asked.
@MainActor @Suite struct SetupWiringTests {
    private let anna = SetupItem(kind: .account, label: "anna@example.org")
    private let bo = SetupItem(kind: .account, label: "bo@example.org")
    private let key = SetupItem(kind: .contactKey, label: "cy@example.org")

    @Test func restoredAccountsKeepSavingToThePhone() async throws {
        let phone = FakePhone()
        let export = PhoneExport(phone: phone)
        let world = try await MailWorld.make(phone: export)
        let contacts = world.app.setup.phoneContactsForSetup()
        #expect(await contacts.saving([anna, key, bo]) == [anna, bo])
        #expect(export.saves("anna@example.org") && export.saves("bo@example.org"))
        #expect(!export.saves("cy@example.org"))
        #expect(await contacts.ask())

        #expect(await contacts.turnOff([bo]) == [bo])
        #expect(export.saves("anna@example.org") && !export.saves("bo@example.org"))
    }

    @Test func refusedAccessIsTheAnswer() async throws {
        let world = try await MailWorld.make(phone: PhoneExport(phone: FakePhone(grants: false)))
        #expect(await !world.app.setup.phoneContactsForSetup().ask())
    }

    /// A build without the phone's Contacts (the Mac) saves nothing there and asks nothing.
    @Test func withoutThePhonesContactsNothingIsSaved() async throws {
        let world = try await MailWorld.make()
        let contacts = world.app.setup.phoneContactsForSetup()
        #expect(await contacts.saving([anna]).isEmpty)
        #expect(await !contacts.ask())
        #expect(await contacts.turnOff([anna]).isEmpty)
    }
}
