// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import OutwrightClient

extension NotificationsModel {
    /// Once the engine has started: where the build's offering leaves push out, each account with
    /// push on goes over to local notices, its Notifications switch (`notifications.<account>`) on
    /// first, so a stop in between never leaves an account with neither, then push switched off
    /// (whatever the servers answer, as switching off does). Nothing changes where push is included.
    public func movePushToLocalWhereNotIncluded() async {
        guard app?.modules.offering?.includes(.push) == false, support != nil else { return }
        guard let status = await onEngine({ client throws(ClientError) in try await client.pushStatus() }) else {
            return
        }
        for account in status.accounts where account.isEnabled {
            let id = account.account
            let key = "notifications.\(id)"
            await onEngine { client throws(ClientError) in try await client.setSetting(key, to: true) }
            await onEngine { client throws(ClientError) in try await client.disablePush(account: id) }
        }
    }
}
