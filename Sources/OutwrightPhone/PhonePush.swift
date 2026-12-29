// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

public import Foundation
import OutwrightClient
public import OutwrightUI

/// The app's push, all of it the engine's (`push.*`): where this build can push, and the relay's
/// wake.
public enum PhonePush {
    /// The longest subscription id a wake may carry.
    static let maxWake = 128

    /// What settings needs of the phone for the Notifications switch, where this build can push (a
    /// relay and an app group's container); whether push is offered for an account is the engine's.
    @MainActor
    public static func support(
        relay: URL?, container: URL?, ask: @escaping @Sendable () async -> Bool,
        register: @escaping @MainActor () -> Void
    ) -> PushSupport? {
        guard relay != nil, container != nil else { return nil }
        return PushSupport(askPermission: ask, registerForRemote: register)
    }

    /// Whether a background push is the relay's wake (`w`: a subscription id), a day before
    /// something of push lapses.
    public static func isWake(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let wake = userInfo["w"] as? String else { return false }
        return !wake.isEmpty && wake.utf8.count <= maxWake
    }
}

/// The shared app group's container, where the engine's home is and the Swift engine's store was
/// (the handover reads it, `HandoverPlaces`). Nil where there is no container (an unsigned or
/// simulator build): push is then unavailable.
public enum PushPlaces {
    /// The build's app group's container (Info.plist `OutwrightAppGroup`); none in the open build.
    public static var container: URL? {
        container(appGroup: BuildSettings.main.appGroup) {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        }
    }

    /// Reports a build that names an app group whose container `lookup` does not find (an app not
    /// signed with the group): our build's fault, which turns push off on every device.
    @MainActor
    public static func reportMissing(appGroup: String?, lookup: (String) -> URL?, faults: Faults?) {
        guard let appGroup, lookup(appGroup) == nil else { return }
        faults?.report(Fault(kind: "build.entitlement", detail: "no container for the app group"))
    }

    /// The container of `appGroup`, found by `lookup` (the file manager's); nil without an app group.
    public static func container(appGroup: String?, lookup: (String) -> URL?) -> URL? {
        guard let appGroup else { return nil }
        return lookup(appGroup)
    }
}
