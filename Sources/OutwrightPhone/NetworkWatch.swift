// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Network

/// Whether the network changed: another usable network than the one before (Wi-Fi to mobile,
/// another Wi-Fi, back after none). The first is the network the app started on, not a change.
public struct NetworkChanges: Sendable {
    private var last: String?

    public init() {}

    /// What tells one network from another: its interfaces and its gateways, since the gateways tell
    /// one Wi-Fi from the next, which keeps the interface's name.
    static func signature(interfaces: [String], gateways: [String]) -> String {
        (interfaces + gateways).joined(separator: ",")
    }

    /// Takes the network now (`signature`: its interfaces and gateways; `usable`: whether it is
    /// satisfied) and answers whether the app should open its connections again.
    public mutating func changed(signature: String, usable: Bool) -> Bool {
        let now = usable ? signature : ""
        defer { last = now }
        guard let previous = last, previous != now, usable else { return false }
        return true
    }
}

/// Tells the app when the phone is on another network: the IDLE connections may then be dead
/// without a word, and are opened again. It also hands on every path's expensive and constrained
/// flags, which the app turns into whether the connection is metered (`AppModel.networkPath`).
@MainActor
public enum NetworkWatch {
    private static var monitor: NWPathMonitor?
    private static var changes = NetworkChanges()

    /// Starts watching, once; `changed` runs on the main actor for each new usable network, and
    /// `path` for every path the system gives (the first at once), with its expensive and
    /// constrained flags.
    public static func start(
        _ changed: @escaping @MainActor () -> Void,
        path: @escaping @MainActor (_ expensive: Bool, _ constrained: Bool) -> Void
    ) {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { update in
            let usable = update.status == .satisfied
            let signature = NetworkChanges.signature(
                interfaces: update.availableInterfaces.map(\.name), gateways: update.gateways.map { "\($0)" })
            let (expensive, constrained) = (update.isExpensive, update.isConstrained)
            Task { @MainActor in
                path(expensive, constrained)
                if changes.changed(signature: signature, usable: usable) { changed() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.outwright.network"))
        self.monitor = monitor
    }
}
