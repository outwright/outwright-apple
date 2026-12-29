// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient
import OutwrightClientFakes
import SwiftUI
import Synchronization
import Testing

@testable import OutwrightUI

/// Counts calls, from any thread.
final class Counter: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func add() { value.withLock { $0 += 1 } }
}

/// The Notifications switch over the engine: push (`push.*`) where the engine offers it, the
/// `notifications.<account>` setting for the switch itself.
@MainActor struct NotificationsWorld {
    let world: MailWorld
    let anna: String

    var app: AppModel { world.app }
    var mail: FakeMailEngine { world.mail }

    /// `push`: the phone can push (a relay); `offered`: the engine offers push, and for Anna;
    /// `allowed`: the owner lets Outwright notify. Registering for remote notifications has APNs
    /// hand over a token at once.
    static func make(
        push: Bool = true, offered: Bool = true, allowed: Bool = true, tokenComes: Bool = true,
        _ change: @escaping @Sendable (inout FakeAccounts, String) -> Void = { _, _ in }
    ) async throws -> NotificationsWorld {
        var anna = ""
        let registered = Counter()
        let world = try await MailWorld.make(prepare: { app in
            app.push.notifyPermission = { allowed }
            if push {
                app.push.support = PushSupport(
                    askPermission: { allowed },
                    registerForRemote: { [weak app] in
                        registered.add()
                        if tokenComes { Task { await app?.push.pushTokenArrived(Data([1, 2, 3])) } }
                    })
            }
        }) { mail in
            anna = await mail.addAccount("anna@example.org")
            let id = anna
            await mail.changeAccounts { accounts in
                accounts.pushOffered = offered
                change(&accounts, id)
            }
        }
        return NotificationsWorld(world: world, anna: anna)
    }

    func model(pushIncluded: Bool? = nil) throws -> NotificationsToggleModel {
        let account = try #require(app.engineAccounts.first { $0.id == anna })
        return NotificationsToggleModel(account: account, app: app, pushIncluded: pushIncluded)
    }

    /// The switch as the engine keeps it.
    func switched() async -> Bool? {
        await mail.accountsFake.settings["notifications.\(anna)"]?.bool
    }

    /// Waits until the engine has told how the switch ended: nothing is on its way.
    func ended(_ model: NotificationsToggleModel) async throws {
        try await waitUntil("the switch ended") { !model.isWorking }
    }

    func pushOn() async -> Bool {
        await mail.accountsFake.push[anna]?.enabled ?? false
    }
}

/// A build's offering that includes push or leaves it out.
@MainActor final class FakeOffering: Offering {
    let pushIncluded: Bool

    init(pushIncluded: Bool) {
        self.pushIncluded = pushIncluded
    }

    func includes(_ feature: OfferedFeature) -> Bool { pushIncluded }
    func note(for feature: OfferedFeature) -> Text { Text(verbatim: "") }
    func linkTitle() -> Text { Text(verbatim: "") }
    func page() -> AnyView { AnyView(EmptyView()) }
}
