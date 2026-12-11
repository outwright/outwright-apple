// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation
import Network
public import OutwrightUI

/// Tells the daemon whether the Mac's connection is metered (a phone's hotspot, Low Data Mode):
/// the daemon, in Go, cannot see the system's network path, so the app hands on every path's
/// expensive and constrained flags (`AppModel.networkPath`) while it runs. The daemon keeps the
/// last word it was told when the app quits.
@MainActor
public enum MacNetworkWatch {
    private static var monitor: NWPathMonitor?

    /// Starts watching, once, for `model`.
    public static func start(_ model: AppModel) {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak model] update in
            let (expensive, constrained) = (update.isExpensive, update.isConstrained)
            Task { @MainActor in model?.networkPath(expensive: expensive, constrained: constrained) }
        }
        monitor.start(queue: DispatchQueue(label: "app.outwright.mac.network"))
        self.monitor = monitor
    }
}
