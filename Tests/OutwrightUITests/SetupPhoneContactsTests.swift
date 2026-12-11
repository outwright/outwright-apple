// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import Synchronization
import Testing

@testable import OutwrightUI

/// Restored accounts that came with saving their contacts to the phone on.
extension SetupModelTests {
    /// Records what the phone's Contacts were asked and turned off.
    final class PhoneContacts: Sendable {
        let allows: Bool
        /// Accounts whose switch cannot be changed.
        let stuck: [String]
        private let held = Mutex(PhoneContactsAsked())
        var asked: Int { held.withLock { $0.asked } }
        var off: [SetupItem] { held.withLock { $0.off } }
        /// What the app was told to keep saving to the phone.
        var saved: [SetupItem] { held.withLock { $0.saved } }

        init(allows: Bool, stuck: [String] = []) {
            self.allows = allows
            self.stuck = stuck
        }

        var setup: SetupPhoneContacts {
            SetupPhoneContacts(
                saving: { came in
                    self.held.withLock { $0.saved += came }
                    return came
                },
                ask: {
                    self.held.withLock { $0.asked += 1 }
                    return self.allows
                },
                turnOff: { items in
                    let off = items.filter { !self.stuck.contains($0.label) }
                    self.held.withLock { $0.off += off }
                    return off
                })
        }
    }

    func restored(with contacts: PhoneContacts, saving: [String]) async throws -> SetupModel {
        let fake = FakeSetup()
        fake.change { $0.savesContactsToPhone = saving }
        let url = try Self.file(fake)
        defer { Self.remove(url) }
        let model = try await Self.model(fake, phoneContacts: contacts.setup)
        await model.open(url)
        await model.enter(Self.typed)
        await model.restore()
        return model
    }

    /// Added accounts that came with saving their contacts to the phone on (the engine's report) ask
    /// for access once; refused, the switch goes off for them and the report says so.
    @Test func restoredAccountsThatSaveToThePhoneAskForAccess() async throws {
        let pat = SetupItem(kind: .account, label: "pat@example.org")
        let refused = PhoneContacts(allows: false)
        let model = try await restored(with: refused, saving: ["pat@example.org"])
        #expect(refused.saved == [pat])
        #expect(refused.asked == 1)
        #expect(refused.off == [pat])
        #expect(model.state == .report(SetupReport(
            added: FakeSetup.twoAccounts, phoneContactsOff: [pat], savesContactsToPhone: [pat])))

        let allowed = PhoneContacts(allows: true)
        let kept = try await restored(with: allowed, saving: ["pat@example.org"])
        #expect(allowed.asked == 1)
        #expect(allowed.off.isEmpty)
        #expect(kept.state == .report(SetupReport(added: FakeSetup.twoAccounts, savesContactsToPhone: [pat])))

        // A switch that could not be turned off is not reported as off.
        let stuck = PhoneContacts(allows: false, stuck: ["pat@example.org"])
        let still = try await restored(with: stuck, saving: ["pat@example.org"])
        #expect(still.state == .report(SetupReport(added: FakeSetup.twoAccounts, savesContactsToPhone: [pat])))

        let none = PhoneContacts(allows: false)
        _ = try await restored(with: none, saving: [])
        #expect(none.asked == 0)
        #expect(none.off.isEmpty)
    }
}

/// What the phone's Contacts were asked, turned off and kept saving.
struct PhoneContactsAsked {
    var asked = 0
    var off: [SetupItem] = []
    var saved: [SetupItem] = []
}
