// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import OutwrightClient

/// The phone's clock moved: the calendar is laid out again.
extension AppModel {
    /// The phone moved to another time zone: the events are laid out again for it.
    public func phoneZoneChanged() async {
        await tellEngineTheZone()
        clockChanges &+= 1
    }

    /// Midnight passed: the events are laid out for the new day's window.
    public func dayChanged() async {
        await onEngine { client throws(ClientError) in try await client.dayChanged() }
        clockChanges &+= 1
    }
}

extension AppModel {
    /// Tells the engine the phone's zone, which it cannot read where it runs: at its start, and at
    /// every change.
    func tellEngineTheZone() async {
        // `TimeZone.current` is cached until the system's zone is read again.
        NSTimeZone.resetSystemTimeZone()
        let zone = TimeZone.current.identifier
        await onEngine { client throws(ClientError) in try await client.zoneChanged(zone) }
    }
}
