// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

extension NotificationsModel {
    /// Once the engine has started: where the build's offering leaves push out, each account with
    /// push on goes over to local notices, its Notifications switch (`notifications.<account>`) on
    /// first, so a stop in between never leaves an account with neither, then push switched off
    /// (whatever the servers answer, as switching off does). An account whose switch could not be
    /// kept on keeps push, and is tried again at the next launch. Nothing changes where push is included.
    /// The engine is told first whether push is included (`push.included`); when it could not be
    /// told, nothing moves this launch. Once told it is included, where the engine says that changed
    /// what it held, push is renewed.
    public func movePushToLocalWhereNotIncluded() async {
        guard support != nil else { return }
        // No offering is a build that includes everything.
        let included = app?.modules.offering?.includes(.push) ?? true
        let changed = await onEngine { client throws(ClientError) in try await client.setPushIncluded(included) }
        // Untold, the engine may hold an older "included": what it would set up again stays this launch.
        guard let changed else { return }
        // A renewal before the engine was told otherwise than it held (the app coming to the front at
        // launch, or a store started afresh) set nothing up: renewed now, once this launch, whenever
        // it last was. Told as it held, what the renewals set up was right (#306).
        if included, changed {
            lastRenewal = nil
            await renewPush()
        }
        guard app?.modules.offering?.includes(.push) == false, support != nil else { return }
        guard let status = await onEngine({ client throws(ClientError) in try await client.pushStatus() }) else {
            return
        }
        for account in status.accounts where account.isEnabled {
            let id = account.account
            let key = "notifications.\(id)"
            let kept = await onEngine { client throws(ClientError) in try await client.setSetting(key, to: true) }
            guard kept != nil else { continue }
            await onEngine { client throws(ClientError) in try await client.disablePush(account: id, wait: false) }
        }
    }
}
