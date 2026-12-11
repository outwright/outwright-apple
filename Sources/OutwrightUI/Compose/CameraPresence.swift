// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Observation

/// Whether there is a camera to offer under Attach: the system is asked once, when compose opens,
/// off the main actor (on a Mac the question looks through every capture device), never as the
/// toolbar is drawn. Not offered until the answer comes.
@MainActor @Observable
final class CameraPresence {
    private(set) var isAvailable = false
    @ObservationIgnored private let probe: @Sendable () async -> Bool
    @ObservationIgnored private var asked = false

    init(probe: @escaping @Sendable () async -> Bool = CameraPicker.probe) {
        self.probe = probe
    }

    /// Asks the system, the first time only.
    func check() async {
        guard !asked else { return }
        asked = true
        let probe = probe
        let found = await Task.detached(priority: .userInitiated) { await probe() }.value
        if found != isAvailable { isAvailable = found }
    }
}
